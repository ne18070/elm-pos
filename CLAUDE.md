# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```bash
# Development
yarn dev              # Electron desktop (Next.js on :3000 + Electron window)
yarn web:dev          # Web only on :3001 (no Electron)

# Type checking & linting
yarn typecheck        # tsc --noEmit (root tsconfig — covers main + types)
cd renderer && npx tsc --noEmit   # typecheck renderer only
yarn lint             # eslint on .ts/.tsx

# Production builds
yarn web:build && yarn web:start  # Web (Vercel-style)
yarn dist:win / dist:mac / dist:linux  # Electron installers

# Mobile (Capacitor — companion app under (mobile) route group, /m/*)
yarn mobile:build     # next build (static export) + cap sync
yarn mobile:ios / yarn mobile:android  # open native IDE (Xcode / Android Studio)

# Flutter buyer app « ELM Boutique » (buyer_app/) — android/ & ios/ are generated, not committed
cd buyer_app && flutter create --org com.elmapp --project-name elm_boutique --platforms android,ios . && python tool/configure_platforms.py
flutter run --dart-define=SUPABASE_URL=<url> --dart-define=SUPABASE_ANON_KEY=<anon key>
flutter test          # unit tests (format, liens, panier)

# Tests (Playwright, tests/*.spec.ts)
yarn playwright test                     # full suite, all browsers
yarn playwright test tests/dossiers.spec.ts  # single file
yarn playwright test -g "test name"      # single test by title
yarn playwright show-report               # view last HTML report

# Supabase
# Merging to main applies the new files of supabase/migrations to PRODUCTION (Supabase GitHub integration) — see « Migrations are applied by the GitHub integration »
```

## Architecture

```
elm-pos/
├── main/         Electron main process (window, IPC handlers, SQLite offline store)
├── hardware/     Hardware drivers — printer (ESC/POS USB+TCP), scanner (HID), NFC
├── renderer/     Next.js 14 App Router — the entire UI, shared across Electron, web & Capacitor mobile
├── services/     Supabase data layer — imported by both main and renderer
├── domain/       Pure business-logic services (order/payment/coupon totals & validation) — no I/O, no Supabase import
├── types/        Shared TypeScript types (import via @pos-types alias)
├── supabase/migrations/  PostgreSQL schema, RLS policies, functions — apply in order
├── android/, ios/  Capacitor native shells (generated; app code stays in renderer/)
├── buyer_app/   Flutter buyer app « ELM Boutique » (com.elmapp.mobile) — directory of ELM boutiques & services (RPC list_directory_businesses, opt-out via businesses.directory_listed), product orders, service requests; « Espace partenaire » (`lib/partner/`, home drawer; « Créer ma boutique » signs up account + business in trial, choice « Boutique » / « Services » → `create_business_v2` sector `boutique` / `services`, migration 187 — also offered as « Services / Atelier » in the web `/onboarding`) where owner/admin/manager accounts manage products (+ categories for owner/admin), online orders (`source = 'boutique'`: collect via `complete_order_payment`, hand over via `confirm_order_delivery`, `cancel_order`), work orders + « Prestations » (`service_catalog` / `service_categories`) when the business has the `service` feature (status changes + `/api/client-push/notify`; tabs ordered by `sellsProducts` / `isServiceFirst`, a services-only business has no Produits/Commandes tab), an expired/absent subscription (`get_my_subscription`, same rule as the web) blocks the space, and the « Ma boutique » tab (logo/name/phone/address on `businesses`, `directory_listed`, link/QR); « Inviter mes clients » (owner/admin/manager — drawer + « Ma boutique › Inviter mes contacts », `lib/partner/invite_clients_screen.dart` / `invite_clients.dart`, `flutter_contacts`): disclosure screen first, then the phone's contacts are matched ON THE PHONE against the numbers of the clients already linked to this shop (`PartnerRepository.appLinkedPhones` → `client_app_links`, `normalizePhone` = `public.normalize_phone`) — contacts are never uploaded, and « Déjà clients dans l'appli » only covers clients linked to THIS shop (telling whether any number has the app would reveal who uses ELM); others get « Inviter » (wa.me with the shop link, `clientInviteMessage`), sent invitations are remembered on the phone per business (`InviteHistory`), « Partager à plusieurs » uses the share sheet; partner menu = left drawer (`lib/partner/partner_drawer.dart`: avatar header, groups Compte / Paramètres / Aide, logout pinned at the bottom, « Abonnement » owner-only, « Mise en route » card for owner/admin); the buyer home has the same left drawer (`lib/widgets/client_drawer.dart`, hamburger in the navy header, shared `lib/widgets/drawer_items.dart`): header = client initials/name/phone + « Vérifié / À vérifier » (or « Créer mon compte client »), groups Compte (Mon espace, Ouvrir un lien de boutique, Mon compte client, Espace partenaire) / Paramètres (Notifications, Boutiques bloquées) / Aide, then « ELM Boutique · version X.Y.Z » (`AppVersionLabel` in `drawer_items.dart`, also at the end of every `PartnerDrawerShell`; version name only, the split-per-ABI build number is prefixed), « Se déconnecter de ce téléphone » pinned at the bottom (opens `ClientAccountScreen(signOutOnOpen: true)` so the warning reflects the account's recovery means); both drawers start with `UpdateBanner` (`lib/widgets/update_banner.dart`) while `UpdateService.available` holds a newer version (APK, Play, or Play-downloaded → « Redémarrer »), still shown after « Plus tard » — `UpdateService.installAvailable`; onboarding-aware bottom bar (`lib/partner/partner_nav.dart`): 4 tabs at most: a business with products AND services has ONE « Catalogue » tab (`PartnerTab.offers`, Produits / Prestations switch on top, `OffersSection`, main activity selected first, then the last part picked on this phone — `PartnerNavStore.offersSection`) instead of Produits + Prestations; a NEW business (owner/admin, no product nor service) gets only the setup tabs (Ma boutique + Produits / Prestations / Catalogue) — Commandes / Atelier appear once phone + first offer are published (`partnerSetupEssentialsDone`), on « Afficher tous les onglets », or as soon as they have pending work; tab order is fixed (reduced = subsequence of full), added tabs pulse (`PulseHighlight`) until first visit; phase + new tabs stored per business in SharedPreferences, existing businesses always get the full bar. The space OPENS on the first work tab (`partnerHomeTab`: Commandes, or Atelier when services come first; Ma boutique only during onboarding). On a team phone (`PartnerSession.blocksClientAccount`) the buyer home header shows « Ma boutique » (opens the partner space) instead of « Mon espace », which stays in the drawer. The partner space, `GestionHome` and `LivreurHome` share ONE left drawer model (`PartnerDrawerShell` + `PartnerDrawerHeader` + `partnerHelpItems` in `lib/partner/partner_drawer.dart`): same header, groups, Aide, « Supprimer mon compte » (store rule: phone livreurs create their account in the app), and at the bottom the way back (« Retour à l'annuaire » / « Retour à <boutique> ») + « Se déconnecter » — no ⋮ menu for these screens. The partner ☰ shows a dot when the menu holds something to handle (`_menuNeedsAttention`: unanswered reviews, livreur cash ≠ 0, read at shop load and on resume). Partner lists open on what needs action: Atelier switches to « Rendez-vous » when requests await an answer (`workshopShowsAppointments`, never back automatically), work orders show the first non-empty status (`workshopStatusFor`) until a status is picked or an order opened, and « Commandes » has a local search (name, reference, phone digits ≥ 3, `orderMatchesSearch`) over the loaded orders, all filters. In « Mes livraisons » opened by a manager, the way back also stays in the app bar (« Ma boutique » / « Gestion », `exitToGestion`). The partner space runs on a SEPARATE SupabaseClient — public read policies are `TO anon`, so the buyer client must stay anonymous; « Mon compte client » (`lib/data/client_account.dart`, migration 178) = account: device secret + name/phone, the phone proven by SMS/WhatsApp (migration 201); a shop is linked AUTOMATICALLY at the client's first in-app order, service request or appointment request with the verified number (`ClientAccount.linkAfterRequest` → `client_app_link_after_request(kind order|service|appointment, token)`, migration 202 — created < 1 h, same verified number, not under watch, a link the client unlinked is never reactivated, but one removed by a number change (`client_app_links.unlinked_reason` `phone_changed` / `phone_reassigned`, migration 242 — `client` for « Délier », NULL = unknown, never reactivated) comes back when the client orders again with that verified number; migration 203 adds kind `tracking`: a verified client opening a `/track` link in the app (`TrackingScreen`, work order created at the counter) links that shop if the work order has the same number, up to 30 days old — 30 days so a recycled number doesn't open the former holder's old history; the service/appointment forms prefill the account phone) — the counter QR scan and the shop invitation codes (« J'ai un code boutique », migrations 178/191) are REMOVED from the app and the web (RPCs kept for old app versions); ordering in the app REQUIRES a verified number (`CheckoutScreen`: creates the account from the form if needed, then `SmsCodeScreen`; the order phone is the account phone, changed only in « Mon compte client »); client account and partner space are mutually exclusive on a phone for NEW sessions (`PartnerSession.blocksClientAccount`, `ClientAccount.assertNoPartnerSession`, blocking views in `PartnerScreen` / `ClientAccountScreen`) — EXCEPT livreur-only accounts (a livreur is also a client): `blocksClientAccount` is false for a phone account (no email) or a saved livreur-only session, and the blocked view `_ClientConnectedView` offers « Connexion livreur par numéro » / « J'ai un compte livreur avec email » (`_openLivreurLogin` sets `PartnerSession.livreurCheckPending`: at the first role read, an account that manages a shop, or is livreur nowhere, is signed out with `livreurRefusal`) — a phone that already had both keeps both: an open partner session wins in `PartnerScreen` and checkout only blocks when the client account would have to be created (forcing a sign-out could delete an account without recovery means) — the link is per (account, business, normalized phone) and makes `/api/client-push/notify` push every work order of that number to every phone of the account; global client account (migration 199): `client_accounts` holds the identity, each `client_app_devices` row (device secret) belongs to one account, links are soft-unlinked (`unlinked_at`, reactivated by a new scan/invite — shops keep the row + `activity_logs`), a new phone joins with a transfer code (8 chars, 10 min, shown by another phone of the account) or the recovery code (16 chars, noted by the client) via `client_app_join_account` (`JoinAccountScreen`) — NEVER via an invite or a counter scan (a shop could otherwise open the client's whole account across shops); « Mon espace » items placed on the phone (in-app orders, link-opened trackings, appointments) are mirrored to `client_account_items` through `LocalStore.sync` and restored by `ClientAccount.syncItems` (items not yet confirmed by the server stay in `client_app_items_pending`, retried on each sync and kept on the phone if it gets disconnected); passkeys follow an account merge except into an account under watch (`trg_client_passkeys_move_guard`); « Se déconnecter de ce téléphone » (`client_app_sign_out` + `client_push_forget_device`) wipes the client's data from the phone (`LocalStore.clearAccountData`, favorites/recents stay); a phone the server no longer knows (signed out by an SMS recovery or a strong join elsewhere, account deleted on another phone) is NEVER silently re-registered — `client_app_register(p_create => false)` raises `no_data_found` (hint `signed_out`), the app wipes it and shows « Ce téléphone a été déconnecté » (`ClientAccount.wasDisconnected`), and the evicted phones get a `signed_out` push via `/api/client-push/recovery-alert`; optional passkey (migration 200, third recovery method, NOT Supabase Auth passkeys — those need a confirmed email/phone user and the buyer client must stay anonymous): `client_account_passkeys`, WebAuthn verified by `/api/client-app/passkey/[step]` (`@simplewebauthn/server`, `renderer/lib/client-passkey.ts`; RP ID `www.elm-app.click` = `PASSKEY_RP_ID` in `configure_platforms.py` — changing it breaks every passkey; Android origin `android:apk-key-hash:` from `ANDROID_SHA256_CERT_FINGERPRINTS`; `assetlinks.json` has `get_login_creds`, AASA has `webcredentials`), Flutter plugin `passkeys` (« Mon compte › Créer une clé d'accès », « J'ai déjà un compte › Utiliser ma clé d'accès »); phone verified by SMS (migration 201 — Supabase Auth Phone provider via Twilio used ONLY to prove the number, on a temporary in-memory SupabaseClient in `ClientAccount` closed right after, `SmsCodeScreen`; `client_accounts.verified_phone` unique) + recovery by SMS (`client_app_recover_by_phone`, « J'ai déjà un compte › Par SMS ») hardened against SIM swap and recycled numbers: always a hold (24 h, 72 h if no device active for 30 days) with a push to every phone of the account (`/api/client-push/recovery-alert`, url `/mon-compte`) and « Ce n'est pas moi » (`client_app_cancel_recovery`, SMS blocked 7 days); completion signs out the other phones and puts the account 14 days « sous surveillance » (`sms_recovered_at`, triggers `*_watch_guard`, error hint `under_watch`: no phone change, recovery/transfer code, passkey add/delete, account deletion or merge); a strong method (recovery code, passkey → `_client_app_strong_attach`: lifts the watch, attaches, then `_client_app_strong_join`) evicts SMS-recovered phones (`signed_out` push), clears the verification, blocks SMS 30 days and cancels pending SMS recoveries; a verification is valid 180 days (renewal offered from 150); a number verified on another account still in use (valid + device seen < 90 days) is refused (`phone_in_use`), otherwise it moves and the shop links on that number of its FORMER HOLDERS (accounts whose declared/verified phone it was — not other accounts merely linked to it, e.g. a parent linked to a child's number) are soft-unlinked (`reason: phone_reassigned`, push `phone_reassigned`); a pending SMS recovery keeps the proven number and is re-checked on completion (still the verified number, < 180 days, SMS not blocked); the last phone's sign-out keeps the account only if a recovery code, a passkey or a still-valid (< 180 days) verification exists; passkeys require user verification (UV `required`); [HISTORICAL — removed from the app and the web, replaced by the auto-link of migration 202] remote linking without any link (migration 191 — clients fear links because of scams): client → shop = the shop calls the work-order number itself and the client reads out « Mon code client » (typed by hand, the identity check says so); shop → client = 8-char invitation code (`partner_create_client_invite` from the scan screen, a work order in the app, or the web `/services` order panel « Inviter dans l'app » — `createClientAppInvite`; 7 days, single use, sent to that number with no link) typed in « Mon code client › J'ai un code boutique » (`AcceptInviteScreen`, `client_app_invite_info` / `client_app_accept_invite`, rate-limited per IP and device); never put a link in these messages; the `/track` link stays the fallback; « Mon espace » (`lib/screens/my_tracking_screen.dart`) = Commandes (placed in-app, kept on the phone by `LocalStore.saveMyOrder`, + purchases of linked shops via `client_app_purchases`, migration 182) Services (work orders + appointment requests — never say « ordre de travail », see « Wording of work orders ») and Fidélité (`client_app_loyalty`, migration 184: identity proven by the linked phone, balance computed by client name like the POS); order steps are pushed by `/api/client-push/order-notify` (trigger `trg_orders_client_notify`, migration 183 — phone that ordered in-app via `register_order_push_device` + linked devices, one push per step); « Commander à nouveau » refills the cart (`lib/state/reorder.dart`); what is in progress (orders to pay / hand over, trackings not paid nor cancelled, active appointments) is counted by ONE rule, `MySpaceSummary` (`lib/models/my_space_summary.dart`): tab counts of « Mon espace », its opening tab when none is asked (Services when only a service is in progress, never against the client's own pick) and the count on « Mon espace » in the home header and drawer (phone data only, refreshed on resume and after the screens that add items); appointments (migration 185, « demande + confirmation »): client requests from the services page, shop answers via `respond_appointment` from the partner Atelier tab (Travaux / Rendez-vous) or the web `/services?tab=rendezvous`, client notified by `/api/client-push/appointment-notify`; each new request alerts the shop via `/api/client-push/shop-alert` (migration 186: dashboard Web Push `push_subscriptions` + partner-space phones `partner_push_devices`, registered when ANY business is opened in the partner space (livreurs included, migration 205), removed at partner sign-out; tap opens Atelier › Rendez-vous); migration 205 adds shop alerts for a new online order (`trg_orders_shop_alert`, source `boutique`, kind `order` → web `/orders?tab=online` + app `/partenaire/commandes?business=&commande=`, which opens that order), a new public service request (`trg_service_orders_shop_alert`, kind `service_order`, app only — the dashboard already gets `/api/notify`) and an order assigned to a livreur (`trg_orders_livreur_alert`, kind `livreur_assigned`, that livreur's phones only via `livreur_alert_recipients`, app `/partenaire/livraisons`); app links are parsed by `PartnerAlert.fromUri` → `PartnerScreen(alert:)`. Handled alerts are removed: the app (`lib/partner/partner_alert_cleanup.dart`, `flutter_local_notifications`, Android only — iOS doesn't expose FCM notifications) cancels tray notifications tagged `shop-order-` / `livreur-order-` / `shop-rdv-` once the order is opened, cancelled, delivered or given to a livreur (livreur: started) or the appointment answered — swept on order/appointment list loads and app resume, which also drops the launcher count; the state is read across ALL the account's businesses by `partner_alert_states` (migration 209, `PartnerRepository.alertStates`: team members get their businesses' orders/appointments, a livreur only the orders assigned to him), so an alert whose row is missing is removed (deleted, access removed, given to another livreur); without migration 209 the app falls back to the RLS read, which only returns the displayed business, and removes a missing alert only when the account has a single business (`PartnerRepository.hasSingleBusiness`). The livreur space (`LivreurHome`) reads through the `x-business-id` header of the business it shows (no `switch_business`); an account that manages a shop AND delivers for another opens it from the drawer « Mes livraisons » or the « Nouvelle livraison » alert, and the managed shop is re-activated on return; the dashboard closes its `requireInteraction` Web Push notifications by the same rules (`useAlertCleanup` in the dashboard layout, `renderer/lib/alert-cleanup.ts`). « Notifications » (home drawer, partner-space drawer, `lib/screens/notifications_screen.dart`; leaving it from the partner space re-registers `partner_push_devices`) = per-phone diagnostic (app built with Firebase, permission, FCM token / Google Play services, battery tips for Tecno/Infinix/Xiaomi) + a test push via `/api/client-push/test` (fixed message to the token sent, 1 per 30 s, `data.kind = 'test'`). Crash reports: Firebase Crashlytics (`lib/services/crash_reporting.dart`, Firebase initialised once by `lib/services/firebase_setup.dart` from the `FIREBASE_*` dart-defines, off in debug; `CrashReporting.record` for unexpected handled errors, never personal data; no Crashlytics Gradle plugin on Android — it requires google-services.json, which we don't have — so `configure_platforms.py` writes the build id resource it would inject (`res/values/crashlytics_build_id.xml`, new id per run), no R8 mapping upload). Offline: `lib/data/offline_cache.dart` keeps the raw public rows (directory first page, `businesses` row, products, service catalog) as JSON files; screens show the cached version immediately, then the network one, and keep it with an « Hors ligne » `OfflineBanner` when the network fails; images go through `cached_network_image` (disk cache). Favorites: heart (`lib/widgets/favorite_button.dart`) in the shop / services app bar, stored on the phone only (`LocalStore.favorites`, per business + `VisitKind`, removed when the business is blocked, name/logo refreshed on visit), shown as « Vos favoris » above the recents on the home screen (long press = remove, with « Annuler »). Product & service sharing (`lib/services/product_share.dart`: `ProductShare.share(context, ShareItem.product(...) / ShareItem.service(...))`): « Partager » in the buyer product sheet and the buyer service sheet (`ServiceScreen._showDetails`, opened by tapping a service), on each visible product / service of the partner Produits / Prestations tabs and in their edit app bars (`lib/partner/product_share_action.dart`: `shareProductOf`, `shareServiceOf`). A 1080×1920 visual (`lib/services/product_status_card.dart`, drawn on a Canvas: shop name with the shop link (yellow) right under it at the top, photo — or for a service the business logo, uncropped, else a tools icon —, price pill (« Prix sur devis » when a service costs 0), name, duration line, description when it fits (3 lines max), ELM signature — no call-to-action nor link at the bottom; WhatsApp's top/bottom overlay zones left empty; Archivo font awaited via `GoogleFonts.pendingFonts`) is attached as a FILE so it can go to a WhatsApp Status / story, the text becoming the caption (product: falls back to the raw photo, then text only; service: text only). With the visual, the caption is ONLY « Commandez ici 👉 <direct link> » (service: « Faites votre demande ici 👉 … », `ProductShare.buildCaption`) — the visual already carries name, price and description; without it (raw photo / text only) the full text is sent (`buildText`: name in bold, price (· duration), description cut at 400 chars, « Disponible chez <boutique> » / « Proposé par … », then that line). Direct link = `/boutique/<ref>?produit=<id>` or `/services/<ref>?prestation=<id>` (the visual shows the shorter shop link). A direct link opens that item: in the app via `parseBusinessLink` → `LinkTarget.itemId` (`productId` / `serviceId`) → `BoutiqueScreen(openProductId:)` / `ServiceScreen(openServiceId:)` (sheet opened after the network load; hidden/deleted item → snackbar, the catalogue stays open; App Links / Universal Links already cover `/boutique/` and `/services/`), on the web via `PRODUCT_PARAM` / `SERVICE_PARAM` (`renderer/lib/boutique-routes.ts`) → `ProductDetailModal` in `BoutiqueClient.tsx` / `ServiceDetailModal` in `PublicServiceOrderClient.tsx` (closing removes the parameter from the URL; missing item → notice above the catalogue); iOS needs `NSPhotoLibraryAddUsageDescription` (« Enregistrer l'image », set by `configure_platforms.py`). Reviews (migration 192, « avis vérifiés »): table `business_reviews`, one per purchase — online order paid + delivered via `submit_order_review` (order token, from the order detail of « Mon espace »), service order terminé/payé via `submit_service_order_feedback` (now also writes there; the web `/track` form says it is public); public read only through `business_review_summary` / `list_business_reviews` (signature « Awa D. » derived server-side, never the phone), `rating_avg` / `rating_count` in `list_directory_businesses`; pre-192 private ratings were imported as stars only; `hidden_at` = moderation. App: `ReviewSummaryLine` under the shop name → `ReviewsScreen`, `ReviewForm` (`lib/widgets/review_widgets.dart`). Shop reply (migration 193): one public reply per review (`reply_business_review`, owner/admin/manager, empty text removes it; the review itself is never editable by the shop), returned by `list_business_reviews` and shown as « Réponse de <boutique> »; table readable by owner/admin/manager only (migration 196); managed in the partner space (« Ma boutique › Avis clients », `lib/partner/partner_reviews_screen.dart`, unanswered count badge) and the web dashboard (`/settings?section=reviews`, `ReviewsSection`, `services/supabase/reviews.ts`). Moderation (migration 194): the shop reports a review to ELM (`report_business_review`, reasons insult / personal_data / fake / off_topic / other, once — not re-reportable after a decision) from the same two screens; superadmins decide in `/backoffice/moderation?tab=reviews` (`ReviewModeration`: queues Signalés / Masqués / Derniers avis, `moderate_business_review` hide (with a reason shown to the shop) / restore / dismiss); reported reviews count in the backoffice « Modération » badge. Self-review guard (migration 195): trigger `trg_business_reviews_hold` HOLDS a new review (`held_at` / `held_reasons`: `shop_phone`, `fast` < 30 min after the order, `repeat_client` same phone < 30 days, `burst` ≥ 10 / 24 h) — not public nor in the averages, shown to the shop as « En vérification », until a superadmin publishes it (`moderate_business_review` `approve`, queue « À vérifier »); held reviews also count in the badge. The three push routes derive their URL from the Vault secret `client_push_notify_url` (…/notify → …/order-notify, …/appointment-notify, …/shop-alert)
└── tests/        Playwright end-to-end specs
```

**Critical rule**: `hardware/` is NEVER imported by `renderer/`. Hardware access goes through Electron IPC only.

### Renderer path aliases (defined in `renderer/tsconfig.json`)

| Alias | Resolves to |
|---|---|
| `@/*` | `renderer/*` |
| `@services/*` | `services/*` |
| `@domain/*` | `domain/*` |
| `@pos-types` | `types/index.ts` |

### Next.js route groups

| Group | Purpose |
|---|---|
| `(auth)` | Login, signup, onboarding |
| `(dashboard)` | All authenticated business pages |
| `(public)` | Public-facing pages (boutique, tracking, developers, etc.) |
| `(backoffice)` | Superadmin only |
| `(kiosk)` | Customer-facing display mode |
| `(marketing)` | Landing page, subscribe, privacy — always light mode |
| `(mobile)` | Capacitor owner companion screens, under `/m/*` (owner, orders, clients, inventory, delivery, vehicles, services, contrats, dossiers) — no longer published to the stores (`com.elmapp.mobile` is now the Flutter buyer app, see `buyer_app/`) |

### Three platform targets

The same `renderer/` codebase ships as three builds, distinguished at runtime via `renderer/lib/platform.ts` (`isElectron`, `isCapacitor`, `isWeb` / `getPlatform()`):

| Target | Built via | Notes |
|---|---|---|
| Electron desktop | `yarn dev` / `yarn dist:*` | Full hardware access (printer, scanner, NFC) via IPC; SQLite offline store |
| Web | `yarn web:dev` / `yarn web:build` | Deployed on Vercel; no Electron/hardware IPC — `renderer/lib/ipc.ts` falls back to browser stubs |
| Capacitor mobile (iOS/Android) | `yarn mobile:build` + `mobile:ios`/`mobile:android` | Static export (`ELECTRON_BUILD=1`) wrapped by Capacitor; UI lives under the `(mobile)` route group (`/m/*`); native shells in `android/`, `ios/`. Not published to the stores anymore |

### Data flow

- **Renderer → Supabase**: via `@services/supabase/*.ts` (uses anon key + RLS)
- **Renderer → Hardware**: via `renderer/lib/ipc.ts` → `window.electronAPI` (Electron only) — falls back to browser stubs in web/Capacitor mode
- **API routes (`/api/v1/*`)**: use `SUPABASE_SERVICE_ROLE_KEY` (admin client, bypasses RLS) — authenticated via `X-API-Key` header, see `renderer/lib/api-v1-auth.ts`
- **Domain layer**: `domain/*.service.ts` (order totals/validation, payment, coupons) holds pricing/validation logic shared by the renderer (UI) and the main-process sync engine, so a queued offline order is recomputed identically to one placed online. These files must stay free of Supabase/Electron imports — only pure functions over `@pos-types`.

### Auth architecture

Auth is **client-side only** via `AuthProvider` (`renderer/app/providers/auth-provider.tsx`). The session lives in `localStorage` (Supabase default), which is inaccessible to Next.js middleware running on the server. The middleware at `renderer/middleware.ts` intentionally passes all requests through — this is by design, not an oversight.

`AuthProvider` handles all auth checks: it calls `supabase.auth.getSession()` on mount, listens to `onAuthStateChange`, and re-checks on `window.focus`/`online` events. Unauthenticated users are redirected to `/login` client-side.

**Consequence**: SSR pages must not rely on server-side auth. Data fetching on protected pages goes through RLS-protected Supabase queries — even if the page HTML renders, data won't load without a valid session.

### Supabase admin client

All server route handlers that need `SUPABASE_SERVICE_ROLE_KEY` must import from `renderer/lib/supabase-admin.ts`:

```ts
import { getSupabaseAdmin } from '@/lib/supabase-admin';
```

Never define `getAdmin()` or `createClient(...serviceKey...)` inline in route files. The shared utility is the only place the service role key is used.

Superadmin (backoffice) routes authenticate with `requireSuperadmin(req)` from `renderer/lib/admin-auth.ts`, which returns `{ admin, userId }` or a ready-made error `response`.

### State management (Zustand stores in `renderer/store/`)

- `auth` — user, business, businesses list (persisted to localStorage + sessionStorage)
- `cart` — POS cart state
- `cashSession` — active caisse session
- `subscription` — plan, trial status, feature gates
- `permissions` — role-based permission overrides
- `notifications` — toast queue (use `success()` / `error()` from `useNotificationStore`)
- `sidebar`, `theme`, `realtime`, `customers`

### Auth & routing

`AuthProvider` (`renderer/app/providers/auth-provider.tsx`) runs on every page load. It:
1. Reads the Supabase session
2. Loads user profile, business, subscription, permissions
3. Redirects unauthenticated users away from protected routes

`PUBLIC_PATHS` in that file controls which routes skip auth. Add new public routes there.

### Offline sync (Electron only)

`main/store/local-db.ts` opens a `better-sqlite3` database in the Electron userData dir with a versioned migration runner (`schema_version` table). Writes made while offline go into a `sync_queue` table (`pending` / `synced` / `failed`, with attempt count and `next_retry`) instead of hitting Supabase directly.

`main/ipc/sync.ts` drains that queue: triggered event-driven on network-online, plus a 60s fallback poll (10s when items are pending). Each queued item replays through the Supabase JS client using the same RPCs/tables the online path uses (`create_order` RPC, `orders` update, `payments` insert) — so `domain/order.service.ts` computing identical totals for both paths matters. Renderer-side status/retry comes through the `sync:*` IPC channels (`sync:status`, `sync:queue:add`, `sync:queue:flush`, `sync:retry-failed`).

The main process holds **no Supabase key** (no `.env` exists in an installed app). `AuthProvider` pushes the logged-in user's session to it via `sync:set-auth` (URL + anon key + access token, `null` on sign-out); the queue replays as that user, under RLS and the `create_order` access check (migration 168), and simply waits while nobody is logged in or the token is expired — main never refreshes the token itself (sharing the refresh token would break its rotation).

Outside Electron there is no queue: `enqueueToSync()` returns `false`, and callers must then keep the cart and tell the cashier nothing was saved (`OFFLINE_NOT_SAVED_MESSAGE` in `renderer/lib/net.ts`) — never clear it.

### Delivery flow of online orders (migration 204)

Orders with `delivery_type = 'delivery'` follow steps, on the web (`OrderDeliverySteps` in `OrderDetail`, `/livraison`) and in the partner app (`PartnerOrderScreen`): prepaid → Encaisser → Préparer pour livraison (`start_order_picking`, `picking` = « En préparation ») → Attribuer au livreur (`assign_order_livreur`, `delivery_status` `assigned` = « À livrer ») → Démarrer la livraison (normally the livreur, from « Mes livraisons », where his button reads « À livrer »; the shop can do it for a livreur without an account — `start_order_delivery`, `out_for_delivery` = « À livrer · en route », client push « Commande en route ») → Livrée. Cash on delivery (`orders.requested_payment_method = 'cash'`, now stored by `create_boutique_order` from the checkout's `payment_method`) starts with Préparer pour livraison → Attribuer → Démarrer, then the livreur encaisses before « Livrée » (the step order is enforced by the UIs, not the RPCs). ONE status per online order, same rule in the app (`orderStatusOf`, `orders_tab.dart`) and on the web (`onlineOrderStatus` in `renderer/lib/order-delivery.ts`, used by `orderStatusBadge` for boutique/WhatsApp orders — no separate delivery badge for them): Nouvelle → Payée · à préparer (pickup: « à remettre », orange = action to do, never « Nouvelle ») → En préparation → À livrer → À livrer · en route → Payée & Livrée, or Annulée / Remboursée; the step wins over payment (a cash-on-delivery order goes from « À livrer · en route » to « Payée & Livrée »); a pickup handed over reads « Payée & Retirée » (« Retirée · à encaisser » if unpaid), like the client app. The client's « Mon espace » uses the same steps in its words (`MyOrder.stageLabel`: Payée · en préparation / à livrer / en route, Payée & Livrée / Retirée) — `confirm_order_delivery` refuses an unpaid delivery order (`ENCAISSER_AVANT_LIVRAISON`). Staff role `livreur` (invite / team admin): `trg_business_members_livreur` creates or reactivates its `livreurs` row (`livreurs.user_id`; an older row is linked with `link_livreur_account`, which deactivates the auto row); it sees ONLY orders assigned to it (`is_my_livreur` in `orders_select`, which also requires the livreur membership), may start / encaisser (`complete_order_payment`) / confirm them (`_assert_order_delivery_access`) and nothing else (`_assert_order_access` refuses livreurs: no cancel, refund, assign). Web: permission `view_my_deliveries` (livreur only) → `/mes-livraisons`, its landing page; app: a livreur-only account gets `LivreurHome` (`lib/partner/livreur_home.dart`) instead of the partner tabs. ✋ « Je m'en charge » (migration 206): before assignment a livreur sees the shop's unassigned delivery orders of the last 7 days through `livreur_claimable_orders` (no client phone; RLS still hides them) with a single action, `claim_order_delivery` / `release_order_claim` (`orders.livreur_claim_id`, one claim per order, first come); at most 3 orders IN PROGRESS per livreur (claims + assignments not cancelled and not « Payée · Livrée », `_livreur_open_count`, error `LIMITE_LIVRAISONS`); the shop gets a `livreur_claim` alert (tag `shop-order-<id>`), sees ✋ in the lists, and the claimer is proposed by default at assignment (web select preselected, app « Attribuer à <nom> ✋ »); assigning another livreur drops the claim (`trg_orders_clear_livreur_claim`); unassigning a prepared order keeps it « En préparation ». Two FKs now link orders → livreurs: embed with `livreurs!orders_livreur_id_fkey` / `livreurs!orders_livreur_claim_id_fkey`. Livreur search (migration 207, `lib/partner/livreur_search.dart`): « Rechercher un client » in « Mes livraisons » filters by client name / reference locally, and a phone number (≥ 7 digits) is searched SERVER-side in « À prendre » (`livreur_claimable_orders(p_business_id, p_phone)`, matched on the last 9 digits, error `NUMERO_TROP_COURT`) so client phones are never sent to the livreur's phone; the livreur then raises ✋ on the order. The livreur space also refreshes on a foreground push (`PushService.foregroundLinks`). Livreur without the app: `livreurs_app_status(p_business_id)` (owner/admin/manager; `has_account` = livreur membership, `has_app` = `partner_push_devices` row) → once an order is assigned to a livreur who has no app, the shop gets « Prévenir par WhatsApp » (app `_LivreurWithoutAppCard` / `livreurWhatsAppMessage` in `orders_tab.dart`, web `OrderDeliverySteps` / `livreurAppMessage` in `renderer/lib/delivery-share.ts` — same text: order, client, address, exact position, amount to collect, then the MANDATORY app download link `/telecharger` and how to log in). Delivery point on a map (migration 208): at checkout (`CheckoutScreen`, delivery) « Indiquer ma position sur la carte » opens `LocationPickerScreen` (`flutter_map` + MapTiler tiles in production (`MAPTILER_KEY` dart-define, CI variable/secret of both mobile workflows; `ElmMap` in `lib/widgets/delivery_map.dart`, attribution « © MapTiler © OpenStreetMap contributors » mandatory, drawn by `ElmMap.attribution()` — not flutter_map's `SimpleAttributionWidget`, which prefixes « flutter_map | © »; without the key, public OpenStreetMap tiles for dev only — their policy forbids a high-traffic app; `MAP_TILE_URL` overrides both) —, fixed pin over a movable map, « Ma position » via `geolocator`, permission asked on tap only); the point prefills the empty address field by reverse geocoding (`LocationService.addressOf`: MapTiler with the key, `shortAddressFromMapTiler`; Nominatim without it, app User-Agent; one call per confirmed point; never overwrites typed text) and is sent as `order_data.delivery_location` `{latitude, longitude, address?}` (`DeliveryPoint`, `lib/models/delivery_point.dart`), kept by `create_boutique_order` through `_clean_delivery_location` (only for `delivery`, invalid points ignored) into `orders.delivery_location`; the typed address stays required (lists, receipts). « Itinéraire » then goes to the exact point (`PartnerOrder.directionsUri`, web `mapsUrl`) and the livreur WhatsApp gets « Position exacte : <maps link> ». The last point is kept on the phone with the customer details (`CustomerDetails.location`). Receipts print « Livraison sur : <adresse> » at the bottom of delivery orders (`renderer/lib/receipt-delivery.ts`, `template-config.ts`, `invoice-templates.ts`, ESC/POS in `hardware/printer`).

### Backoffice: app users, ELM notifications, disputes (migration 210)

- `/backoffice/utilisateurs` — client accounts of the buyer app + partner-space phones. `client_accounts` & co. have NO RLS policy: the backoffice reads them only through `admin_app_*` RPCs (`_assert_superadmin()`), which never return secrets or FCM tokens.
- `/backoffice/notifications` — push written by ELM (`app_broadcasts`). `admin_broadcast_create` snapshots the devices into `app_broadcast_targets`; `/api/admin/broadcast` sends one batch per call (`broadcast_claim` removes rows BEFORE sending: resumable, never twice to a device). `kind = 'promo'` only reaches clients who opted in (`client_accounts.news_opt_in_at`, switch in the app's Notifications screen — App Store 4.5.4).
- `/backoffice/suivi` — disputes: search by client phone / order ref / `OT-n` across shops, case timeline (`admin_support_case`), internal ELM notes. `support_events` is written by triggers (`trg_*_support_track` on `orders`, `payments`, `service_orders`, `appointments`) whatever the channel, readable by superadmins only, and must never block a sale (errors → `RAISE WARNING`). To track another column, add it to BOTH the `UPDATE OF` list and the trigger argument.
- Shared pieces in `renderer/app/(backoffice)/backoffice/components/`, never copied into a page: `PageHeader` (+ `SearchField`, `RefreshButton`), `Pagination`, `CopyButton`, `SlugBadge`, `DrawerActions`, `PlanPeriodFields` (+ `periodDays`), `DeleteStructureModal`, `LoadError`. A tab loads its data with `useAdminLoad` (`renderer/hooks/useAdminLoad.ts`): first load failed → `LoadError` with « Réessayer », failed refresh → data kept + toast; services must throw, never return zeros. Menu = `navGroups` in `backoffice/layout.tsx` (Clients, Facturation, App mobile, Assistance, Système; drawer below `md`): a new page goes into one of these groups. Real status of a subscription = `subscriptionStatus`, monthly revenue = `monthlyRecurringRevenue` (`domain/subscription.service.ts`: not expired, annual plans divided by 12, XOF only); `/api/admin/*` calls go through `adminRequest` (`services/supabase/admin-api.ts`).
- New superadmin RPCs: call `public._assert_superadmin()` and `REVOKE ... FROM PUBLIC, anon` (EXECUTE is granted to PUBLIC by default).

### Appointment times not in the past (migration 245)

- `request_appointment` refuses a moment already past TODAY, in the shop's local time (`businesses.timezone`, default Africa/Dakar — also used now for the « 3 next months » date check): a slot once it has ended, an exact time more than 5 min ago (hint `appointment_past`). The app is stricter on purpose (`appointmentSlotOpen` / `appointmentTimeOpen` in `buyer_app/lib/models/appointment.dart`: a slot needs 1 h left, an exact time 30 min ahead) so a phone clock slightly off is never refused by the server.
- Slot end hours (morning 12 h, afternoon 17 h, evening 20 h) live in both `AppointmentSlot.endHour` (app) and the SQL: change both together.
- Expired requests (migration 246): a `requested` appointment whose day has passed, or a `proposed` one whose proposed time has passed, is « Sans réponse » (`Appointment.isExpired`): out of the partner « À traiter » list and badge (`awaitsShop`), no accept / cancel for the client (`currentLabel`, `isActive`), and NOT counted in the 3-pending limit of `request_appointment`. Same rule in both places: change them together. The day itself still counts (the shop can answer).

### Business options in `brand_config` (migration 249)

- Save `businesses.brand_config` options with `mergeBrandConfig(businessId, { key: value })` (`services/supabase/business.ts` → RPC `merge_brand_config`, `brand_config || patch` in the database). Never send the whole object built from the browser's copy (`{ ...business.brand_config, … }`) through `updateBusiness`: it reverted options changed meanwhile on another device. Use the returned object to update the auth store.

### Manual subscription activation (migration 250)

- `activate_subscription` (backoffice « Activer », approved requests) EXTENDS a subscription that is active and not expired from its current end, like the Loov payment (`apply_subscription_payment`, 167): same rule in both, change them together. It returns the new end date; the invoice carries the period really bought.
- A subscription request is approved only through `approve_subscription_request` (`approveSubscriptionRequest`): locks the request, checks it is `pending` (hint `request_processed`), activates and marks it in one transaction. Never activate, then update the request from the browser.

### Business created once, app and web onboarding (migration 256)

- The buyer app and the web onboarding create a first business only through `create_business_with_trial(name, sector, request_id)`: creation, 1-month trial (migration 261) and `onboarding_done` (welcome email) in ONE transaction. The request id is kept on the phone (`pendingBusinessRequestId`, `partner_signup_screen.dart`) until success, so a retry after a network cut returns the business already created instead of a second one; clear it only on success (`clearPendingBusiness`). The app falls back to the old 3-call chain while the function is missing (`PGRST202`). The web `/onboarding` uses it too (`createBusinessWithTrial` in `services/supabase/business.ts`, request id kept per account in localStorage by `renderer/lib/business-request.ts` until success, same `PGRST202` fallback), then `seed_demo_data` (skipped for app signups, no-op on a retry) and opens the new business for this device (`setBusiness` + `switchBusiness`) before the hard reload.
- In the app, ONLY `PartnerScreen` creates the business (auto-create with the pending name, right after signup or after email confirmation); `PartnerSignupScreen` just pops — both creating at once made two businesses. Server guard for installed versions (migration 262): `create_business_v2` returns the business this owner already created under the same name (case/spaces ignored) less than 5 min ago, under a per-account lock.
- `activate_trial_v2` (migration 257): owner of the business only (hint `not_owner`), and it creates a trial ONLY when that owner has no subscription row at all — an existing subscription, even expired, is never put back on trial (renew through `activate_subscription` or a payment). The `on_business_created` trigger already creates the trial at creation; same rule in both.

### Hotel payments (migration 247)

- `hotel_reservations.paid_amount` = sum of its `hotel_payments`. Every payment (deposit, payment during the stay, check-out) goes through `add_hotel_payment` (`addHotelPayment` in `services/supabase/hotel.ts`), which inserts the payment and adds it to `paid_amount` in one transaction. Never compute `paid_amount` in the browser and write it back (concurrent payments were lost, and the check-out counted its payment twice).
- Check-out = `hotel_check_out` (services recounted, total, status, final payment in one transaction); refuses a reservation already checked out / cancelled / no-show (hint `reservation_closed`), so a double click never collects twice.

### Online hotel bookings are requests (migration 270)

- `/reservation/<id>` creates a REQUEST (`hotel_reservations.status = 'requested'`, `source 'public'`), never a confirmed stay: it does NOT block the room, so nobody can fill a hotel from the web. The hotel answers with `respond_hotel_reservation` (`respondReservation`; dashboard `/hotel?tab=reservations`, filter « À confirmer ») → `confirmed` or `declined`; availability is checked at that moment. Anything that counts occupied rooms or expected money must only take `confirmed` / `checked_in` (/ `checked_out`), never « everything but cancelled ».
- « Sans réponse » = still `requested` after the arrival day, computed at read time (`isRequestExpired` / `awaitsAnswer` in `domain/hotel-stay.ts`, `expired` in `get_public_reservation`), no cron. Not confirmable and not counted in the limit of 3 pending requests per number and hotel.
- Price of a stay = `computeRoomTotal` (`domain/hotel-stay.ts`) = `_hotel_room_total` (SQL): Friday and Saturday nights at `weekend_price_per_night` (empty or 0 = normal price). Change both together. The page sends the total it DISPLAYED (`expected_total`, hint `prices_changed`) and a `request_id` (resending never makes a second request).
- Double booking is prevented by `check_hotel_room_availability` (lock per room), whatever the path (dashboard, API, answer to a request). It is skipped when the room and dates of a stay already held don't change (payment, check-in).
- Visitors never read `hotel_reservations`: a public read policy (014) exposed the tokens of every hotel, hence names, phones and emails. The client only goes through `get_public_reservation(token)`.
- Alert: `/shop-alert` kind `hotel_reservation`, tag `shop-hotel-<id>` (swept on the web by `useAlertCleanup`; the app has no hotel module, the text says where to answer). The database webhook « Réservations hôtel » → `/api/notify` also fires on UPDATE: that route only keeps INSERTs that are not requests. Nothing is sent to the client automatically: the answer shows on his page, and the hotel gets « Donner la réponse par WhatsApp » (`answerMessage`).

### Secrets on the phone (buyer app)

- What opens an account — the client account secret (`client_app_secret`) and the partner session (`partner_session_v1`) — goes through `SecureValues` (`buyer_app/lib/data/secure_values.dart`: iOS keychain `first_unlock_this_device`, Android Keystore), never `SharedPreferences`: phone backups copied them, and a restored phone became a clone of the account (no transfer code, no notice to the other phones). Old plain values are moved on first read and removed only once read back.
- `SecureValues.read` throws `SecureValueUnavailable` when the keychain fails: treat it as « maybe present », NEVER create a new secret then (the phone would lose its account). `resetOnError: false` on purpose (the plugin's default wipes everything on a Keystore error, known on some Tecno / Infinix). A failed write stays plain until the next successful access; a failed delete leaves an empty plain marker.
- A new install wipes the keychain (it survives uninstall on iOS; marker `secure_values_installed` in SharedPreferences).
- Android backups are OFF (`configure_platforms.py`: `allowBackup="false"`, `fullBackupContent="false"`, `dataExtractionRules` excluding everything, cloud AND device transfer — `allowBackup` alone no longer stops device transfer from Android 12): favorites and recents don't follow to a new phone; the client account does, through its own recovery means. Order tokens in `LocalStore` are still in `SharedPreferences` (iOS backups keep them).

### Usage measurement in the buyer app (Firebase Analytics)

- `Analytics` (`buyer_app/lib/services/analytics.dart`) is the ONLY entry point: daily users / retention come from the automatic events, the rest from typed methods (`orderSent`, `offerShared`, `partnerAction`, `pushOpened`, `screenOf`…). Never call `FirebaseAnalytics` elsewhere. Off in debug and without Firebase config.
- No personal data, ever: no `setUserId`, no name / phone / address, no id of an account, business, order or product, no text typed or read from the server. Parameters are CLOSED values (enums with a fixed `report` name, `pushCategory` from the link's path, never the link — it carries tracking tokens). Never rename a `report` value: the history would be split. `notification_open` is reserved by Firebase (we log `push_open`).
- Screens: `Analytics.screenOf(context, AnalyticsScreen.x)` at the top of `build` (counted only while the route is current, once per change; routes are unnamed, so no `NavigatorObserver`). Partner tabs: `partnerTabScreen`. Work done in the partner space is logged in `PartnerRepository` after the server succeeded (`PartnerAction`), shares in `ProductShare.share(source:)` only when the sheet was not dismissed.
- Nothing for advertising: `configure_platforms.py` removes the AD_ID / ADSERVICES permissions, sets the consent defaults (ads denied, analytics granted), disables automatic screen reporting, and writes the matching Info.plist keys. iOS without IDFA / AdSupport (no App Tracking Transparency prompt): Flutter builds iOS plugins with Swift Package Manager by default, so the job env `FIREBASE_ANALYTICS_WITHOUT_ADID=true` of `mobile-ios.yml` (read by firebase_analytics' `Package.swift` → `FirebaseAnalyticsCore`, needed by `flutter build ios` AND the fastlane archive) does it. Never write a Podfile from `configure_platforms.py`: in a project whose plugins are all Swift packages it brings CocoaPods back and `flutter build ios` fails (« The sandbox is not in sync with the Podfile.lock »). `Analytics.init` repeats the consent with `setConsent`.
- Android: Analytics reads the app id from resources BEFORE Dart starts, so `configure_platforms.py` writes `res/values/firebase_config.xml` (`google_app_id`, `google_api_key`, `gcm_defaultSenderId`, `project_id`) from the `FIREBASE_*` env of the CI configure step (same checks as `AppConfig.isPushConfigured`; removed when they are missing). Firebase then also starts natively; `FirebaseSetup` keeps that app on `duplicate-app`.
- iOS crash symbols: the fastlane lane `crashlytics_symbols` uploads the archive's dSYMs to Crashlytics right after `build_app` (`upload_symbols_to_crashlytics` with `FIREBASE_IOS_APP_ID`, no GoogleService-Info.plist; `upload-symbols` found in the SPM checkouts or `Pods/`), never blocking the release; the zip is also kept as the `ios-dsym-*` artifact (90 days). Only the dSYMs of THAT archive match its crashes: a later rebuild has other UUIDs.
- The morning summary push carries `data.kind = 'morning_summary'` (its link varies), so its opening is counted whatever the screen it opens.
- Declared in the stores: Play Data safety « App activity / App interactions » + « Device or other IDs » (app instance id), not shared, not for ads, advertising ID « No »; App Store privacy « Usage Data — Product Interaction » + « Identifiers — Device ID », not linked to the user, not used for tracking. Keep the privacy policy in step when adding a kind of data.

### Product photos and thumbnails

- Every product photo is stored at most 1600 px (app: `ImagePicker` in `product_form_screen.dart`; web: `uploadProductImage` redraws it on a canvas, raw file only if the browser can't read it) WITH a 640 px JPEG thumbnail next to it: `<business>/<ts>.<ext>` → `<business>/<ts>_thumb.jpg`, same public bucket `product-images`, no database column. Same rule in `buyer_app/lib/utils/product_thumbnail.dart`, `services/supabase/storage.ts` (`productThumbPath`), `renderer/lib/product-thumb.ts` (`productThumbUrl`) and `scripts/backfill-product-thumbs.mjs`: change them together.
- The app's lists and grids (`ProductImage`, displayed ≤ 640 physical px) load the thumbnail and fall back to the full photo when it is missing (older photos; remembered for the launch). Same on the web shop page (`/boutique/[id]`): the product cards use `ProductThumb` (`renderer/components/boutique/`, lazy-loaded, full photo on error, remembered for the page). The product sheet and zoom load the full photo. A failed thumbnail upload never blocks saving a product.
- Thumbnails of older photos: `node scripts/backfill-product-thumbs.mjs` (dry run) then `--confirm` (writes only missing `_thumb.jpg`, never touches a photo).

### Active business per device (migrations 189, 258, 259)

- The active business is per DEVICE, never per account. RLS goes through `get_user_business_id()` / `get_user_role()`: (1) the `x-business-id` header (189) if the caller is a member, (2) else the business chosen by THIS Supabase session (`session_businesses`, keyed by the JWT `session_id` claim — the same for the whole sign-in, and present in the claims Realtime applies, which has no headers), (3) else the profile `users.business_id` / `users.role`. Policies and RPCs must never read `users.business_id` / `users.role` directly (259 rewrote every policy that did, plus `set_member_role` / `remove_business_member` / `admin_reset_user_password`, which now use `_member_role` of the target business; `is_superadmin` stays on the profile).
- Choose a business with `set_active_business` (web `switchBusiness` in `services/supabase/business.ts`): it writes this session only, never the profile of the other devices (it fills the profile only when that names no business of the account). `switch_business` remains for old clients (profile + caller's session). Without 259, `switchBusiness` falls back to `switch_business`.
- Web: `AuthProvider` calls `switchBusiness` at every load / focus / reconnect, opening the tab's business, else the last one chosen on this device (persisted store), else the profile; the store `user.role` / `user.business_id` are those of the displayed business (`withActiveMembership`), not the stored profile — never `setUser` a raw `users` row. Two tabs of one browser share a session: the last focused wins for Realtime. Product writes check `rpc('get_user_business_id')` (`alignActiveBusiness`).
- Partner app: never `switch_business` in the normal path. `PartnerRepository.activate` sets the header and checks `rpc('get_user_business_id')`; it switches only as a fallback when the server doesn't keep the header (189 missing, no membership), and `_updateBusiness` switches then retries once when a `businesses` update returns no row (server without 258).

### Forms in the buyer app

- A form whose submit button is fixed at the bottom (`bottomNavigationBar`) scrolls in a `SingleChildScrollView` + `Column`, never a `ListView`: a `ListView` only builds the fields near the screen, and `validate()` skips the others. Validate with `validateAndReveal(formKey)` (scrolls to the first wrong field) and show refusals with `SubmitBar(notice:, button:)` above the button (`buyer_app/lib/widgets/form_feedback.dart`), not at the bottom of the form.
- Server refusals shown to a client go through `clientServerMessage` (`lib/utils/server_message.dart`: RPC messages without their `CODE:` prefix, technical errors replaced); partner screens use `partnerErrorMessage`.
- Status colors: `scheme.success` / `warning` (+ containers) from `ElmStatusColors` in `theme.dart`, never fixed `Colors.green` / `orange` (unreadable in dark mode). List loading: `ListSkeleton` (`widgets/common.dart`).

### Product options in the partner app

- Options (sizes, colours…) = `products.variants`, same format as the web `ProductModal` (`id`, `name`, `price_modifier`, `stock_consumption` default 1; stock is the product's, shared). Edited in the app's product form (`lib/partner/product_options.dart`: empty price = product price, presets S→XXL / M→XXL / shoe sizes); fields set by the web (sku…) are kept, and `variants` is written only when the options or the product price changed (`sameVariants`), so a web edit made meanwhile is not overwritten.

### Product sheet and order confirmation (buyer app)

- Product sheet = `showProductSheet` (`lib/widgets/product_sheet.dart`): option, quantity and total are chosen there, « Ajouter au panier » stays fixed at the bottom, and the photo's height is measured so the price and options show without scrolling (tap on the photo = whole photo). The « + » of a product card keeps its one-tap options sheet (`_chooseVariant`).
- What can still be added = `Cart.availableFor` (same limits as `add`: option stock, and product stock shared between options); several at once = `Cart.addMany` (a single cart change).
- `ConfirmationScreen(order:)` shows at once what the phone already knows, how to pay first, then adds the detail read with the token. The order IS sent: a network error never replaces this screen, and « Suivre ma commande » always works. With `alreadySent`, the order passed has no amount, items nor payment method: the shop has the first version. The detail is saved from there, so the delivery code is on the phone even if the client never opens the tracking.
- Web: same behaviour. `ProductSheet` (`renderer/components/boutique/`) opens from a card or a shared link (« Choisir » on a card keeps the quick options window); price and remaining stock = `renderer/lib/boutique-product.ts`, same rules as the app: change both together. The confirmation page IS the client's tracking page: it shows `readSentOrder` (kept for the tab until the detail is read once) with `PaymentCard` first. `getBoutiqueOrder` returns null only for an unknown token and throws on a network error: never tell a client « introuvable » for a network cut.
- `MyOrder.withDetail` is the only place that completes an order with its detail read with the token.

### One client account per phone number (migration 263)

- Not only the verified number: `trg_client_accounts_phone_unique` refuses creating a client account with a number another account already DECLARED or verified, or changing to one (hint `client_account_phone_exists`, message without code). Accepted trade-off decided by ELM: it tells that a number has an account, and a never-verified account keeps its number until deleted from the backoffice. Duplicates older than 263 stay editable while their number doesn't change.
- The app also refuses the example number 77 123 45 67 (`isExamplePhone` in `buyer_app/lib/utils/format.dart`): store test robots copied it.

### Phone numbers in the buyer app (migration 211)

- `withCountryCode` (`buyer_app/lib/utils/format.dart`): a 9-digit number starting with 7 or 3 gets `+221` (same rule as `public.normalize_phone`); anything else is left untouched — never guess another country (`07 08 09 10 11` is an Ivorian mobile). Applied when leaving a `PhoneField` (`lib/widgets/phone_field.dart`, use it for every phone input), on submit, and when reading server rows (`phoneOrNull`).
- Optional second number, to call only (never verified, never used for account links, loyalty or push): `businesses.phone2` (« Ma boutique », `callShop` lets the client choose) and `orders.customer_phone2` (checkout; shown to the shop and the assigned livreur, never in `livreur_claimable_orders`).

### Delivery fees of online orders (migration 212)

- Shop settings: `businesses.delivery_fee` (NULL = the shop does NOT deliver, pickup only — migration 244; 0 = free) and `delivery_free_from` (free from this subtotal), edited in the app (« Ma boutique ») and on the web (Settings). `orders.delivery_fee` is INCLUDED in `orders.total` (`subtotal - discount + tax + delivery_fee`): anything that recomputes or breaks down an order total must handle it (receipts, `update_pending_order`, accounting → account 706).
- Same rule in three places: `_boutique_delivery_fee` (SQL), `DeliveryPricing.feeFor` (app), `boutiqueDeliveryFee` (web). The client sends the fee it DISPLAYED; the server recomputes and refuses a mismatch (`FRAIS_LIVRAISON_MODIFIES`). No `delivery_fee` in the payload (old app versions) = no fee charged.
- Item prices: same principle (migration 241). The client sends the item total it DISPLAYED (`order_data.expected_subtotal`); prices always come from the catalogue and a mismatch is refused (`PRIX_MODIFIES`, hint `prices_changed`), the client reloads its cart. No `expected_subtotal` (old versions) = not checked.

### Delivery code of online orders (migration 213)

- Each online delivery order gets a 4-digit code (`order_delivery_codes`, RLS without policy: never readable by the shop or the livreur), shown to the client only: `get_boutique_order` (`delivery_code`, app order detail / confirmation + web confirmation, kept on the phone for offline) and the « Commande en route » push. Say « code de livraison », never « code de remise » (a buyer reads « discount »).
- « Livrée » goes through `confirm_order_handover(order, code, no_code_reason)` (app `deliverWithCode`, web `useDeliveryCode`): a wrong code is RETURNED, not raised (raising would roll back the try counter), 5 tries, then only « sans le code » with a reason (the client is told by push). `confirm_order_delivery` still works without code (old app versions, bulk delivery, pickups) and is recorded as `unchecked`.
- Proof: `orders.handover_check` (`code` / `no_code` / `unchecked`) + `handover_note` for the shop, `support_events` `handover` / `handover_wrong_code` for disputes, both written by trigger `trg_orders_record_handover`.

- « Démarrer la livraison » then offers to remind the client of the code by WhatsApp (app `offerDeliveryCodeReminder`, web `DeliveryCodeReminder`; same text `departureWhatsAppMessage` / `departureMessage`). The message says WHERE the code is, never the code: whoever sends it would read it.

### Shop location and « Près de moi » (migration 214)

- `businesses.latitude` / `longitude` (both or none, PUBLIC like the address), set on the map in the app (« Ma boutique », `LocationPickerScreen`) or pasted on the web (Settings, `parseCoordinates`). Shown as « Voir sur la carte » / « M'y rendre » (`ShopLocationButton`, web `shopDirectionsUrl`).
- `list_directory_businesses(…, p_lat, p_lng)` sorts by straight-line distance (`distance_m`), shops without a location last. The client position is rounded to ~100 m on the phone (`LocationService.nearbyPosition`), used for sorting only: never store or log it, never ask for the permission at launch, never write a distance-sorted page to the offline cache.

### Livreur position at « Livrée » (migration 215)

- One position per delivery, taken when the ASSIGNED livreur taps « Livrée » in his own space (`LivreurHome`, web `/mes-livraisons`), sent AFTER the delivery by `record_handover_location` (same user, once, < 5 min): it must never delay or block a delivery, and there is no tracking on the way. Never take it from the shop's screens (it would record the shop's position).
- Opt-in by the livreur, per account and per device (`HandoverLocationCard`, `LocalStore.handoverLocation`, web `renderer/lib/handover-location.ts`), never asked in front of the client.
- `orders.handover_location` `{latitude, longitude, accuracy?}` + `handover_distance_m` (to the client's map point) for the shop; `support_events` `handover_location` for disputes. Same wording in `handoverPlaceLabel` (app + web). The GPS is declared by the phone: evidence, not proof.

### Delivery fees by distance (migration 216)

- `businesses.delivery_zones` `[{km, fee}]` (1–6, ascending, NULL = flat `delivery_fee`), straight-line distance from the shop location (214) to the client's point. With zones, `delivery_fee` = « plus loin, ou sans position » (the UIs require it ≥ the highest zone fee, otherwise hiding one's position is cheaper) and `delivery_free_from` applies only inside the zones. Shop without a location → flat fee.
- Same rule in three places, same rounding (meters, point at 6 decimals): `_boutique_delivery_fee(id, subtotal, point)` (SQL), `DeliveryPricing` (app), `boutiqueDeliveryFee` (web). Clients that know zones send `delivery_fee_by_distance: true`; without it the server checks the flat fee, otherwise every order from an old app version would be refused.

### Delivery fee set by the shop (migration 217)

- No delivery without a fee (migration 244): the client must see the exact total before ordering, with no call to the shop. A shop without `delivery_fee` gets no « Livraison » choice (app `DeliveryPricing.offersDelivery`, web `offersDelivery`; shop page « Retrait en boutique uniquement ») and `create_boutique_order` refuses a delivery (hint `delivery_unavailable`) — except with the client's own livreur (232/233). The settings (app « Ma boutique », web Settings) refuse distances or « gratuite dès » without a fee. « À fixer » orders below now only come from old app versions that send no fee.

- `orders.delivery_fee_open` = no fee was announced to the client when ordering (« à voir avec la boutique », or an old app version); « à fixer » while `delivery_fee_set_at` is NULL. The shop sets it with `set_order_delivery_fee` (app `DeliveryFeeDialog`, web `OrderDeliveryFee`): online delivery orders, unpaid, not delivered, never by a livreur. A fee the client DID see when ordering can only go down.
- The client is told by push (`trg_orders_client_notify_fee` → `/order-notify` `event: 'delivery_fee'`, one per change); `client_notified: false` → the shop is offered a WhatsApp message.
- The fee rule now lives in one SQL function, `_boutique_delivery_fee_known` (NULL = not announced).
- While the fee is « à fixer », `complete_order_payment` refuses to collect (`FRAIS_A_FIXER`, hint `delivery_fee_to_set`, migration 241): paid without the fee, the order could never get it. Screens send the shop to set it first (0 = free) and disable the livreur's collect button (`isDeliveryFeeToSet`).

### Failed deliveries and « J'arrive » (migration 218)

- « Non livrée » = `report_delivery_failed(order, reason, note)` (assigned livreur or shop, only while `out_for_delivery`): the order goes back to `delivery_status = 'assigned'` (NOT a new status: old app versions keep working) with `delivery_failed_at` set → label « Non livrée · à relancer » (`isDeliveryFailed`, app + web). `trg_orders_reset_delivery_attempt` clears it when the order leaves again, changes livreur or is delivered; reason and `delivery_failed_count` stay. Shop: `relaunch_order_delivery` (livreur alerted, kind `livreur_relaunch`), other livreur, or cancel.
- Shop alert kind `delivery_failed` has its own tag `shop-echec-<id>`: `shop-order-` alerts are swept as soon as a livreur is assigned.
- « J'arrive » = `announce_delivery_arrival`: one push per departure (amount to prepare + delivery code); returns false when no client phone can be notified → WhatsApp message.
- Client push states that can repeat are `step:marker` (`delivery_failed:<at>`, `arriving:<at>`, `out_for_delivery:<failed count>`): `claim_order_notification` sends each state only once.
- The livreur's note is for the shop only, never shown to the client.

### Server refusals shown to clients (migration 254)

- A NEW refusal a client can receive has no `CODE:` in its message: installed app versions show it as is. Put the code in `HINT` and test the hint in the screens. 254 removed the codes of 240 and 244 by rewriting the live functions: when copying `create_boutique_order` from 244 or `_assert_not_own_shop` from 240, drop them too.

### Order problems reported by the client (migration 251)

- « J'ai un problème avec cette commande » (app order detail, `OrderProblemSection`): `order_problems`, one ACTIVE per order, 3 at most, RLS without policy, no FK to `orders` (deleting the order must not erase the case). Allowed reasons are decided by `_order_problem_reasons` only: `late` (not handed over, paid or delivery, > 1 h old), `not_received` / `wrong_item` (≤ 7 days after handover), `refund_missing` (cancelled / refunded with money received, ≤ 30 days). Reviews stay reserved to delivered orders.
- Statuses: `open` (the shop must answer) → `answered` (the client confirms, or disputes → `open` again) → `solved`; `closed` = ELM's final decision. « 24 h without an answer » is computed at read time (`_order_problem_needs_elm`), no cron; `not_received` and a disputed answer go to ELM at once (`escalated_at`) and stay there until the client confirms.
- Shop (owner/admin/manager): `reply_order_problem` — banner on top of Commandes + card in the order (app `lib/partner/order_problems.dart`, web `OrderProblemPanel.tsx`). An answer changes nothing on the order itself (no refund, no relaunch). Alert kind `order_problem`, tag `shop-probleme-<id>`, swept with `order_problems_awaiting`. ELM: `/backoffice/suivi?tab=problems` (badge in the menu), events `problem_*` in `support_events`. Client push: `/order-notify` `event: 'problem'`.
- Reasons / answers wording is repeated in `domain/order-problem.ts` and `buyer_app/lib/models/order_problem.dart`. The app never asks for a store rating while a problem is active.

- Web client: same button on the confirmation page (`ClientOrderProblem.tsx`, token RPCs in `services/supabase/order-problems.ts`, client wording `PROBLEM_REASONS_CLIENT`). That page shows the order's real step (`clientOrderStatus`, same wording as `MyOrder.stageLabel`) and re-reads it when it becomes visible again.

### An order sent again is never created twice (migration 255)

- The app and the web send `order_data.request_id`, kept on the device per shop until the server answers (`LocalStore.orderRequestId`, web `renderer/lib/order-request.ts`, 1 h at most): after a network cut, the same id returns the order already created (`boutique_order_requests`, RLS without policy) instead of a second one. Clear it only on success, never on a refusal or a network error. `changed: true` = the client edited the order before resending: the FIRST version stands, and the confirmation says so.
- Copy `create_boutique_order` and `get_boutique_order` from 255 for the next change.
- With the client's own livreur (232/233), the shop is paid BEFORE handing the order over: never write « à la livraison » for these orders. `get_boutique_order` returns `own_livreur` (false once the shop delivers itself) and `payment_method`; the web must not look for the method in `notes`.
- `SmsCodeScreen(onPhoneChanged:)` lets a client fix a mistyped number at checkout, only while the number was never verified and no shop is linked (otherwise « Mon compte client »).

### Unanswered appointment reminders (migration 252)

- `send_appointment_reminders()` (pg_cron, every 15 min): two reminders at most to the SHOP for a `requested` appointment, `reminder` 3 h after the request and `last_call` 3 h before the requested moment (18:00 the day before if that falls before 8:00), only between 8:00 and 20:00 shop time, never after the moment has passed. Sent state in `appointment_reminders`, never on `appointments` (`updated_at`, triggers). Same tag `shop-rdv-<id>`, with `renotify` so the browser rings again.

### Morning summary and « À la une » (migration 260)

- « À la une » (never « produit du jour »: the same name for shops and workshops) = ONE product OR service to share as a WhatsApp Status each day. Rule in `_daily_pick_candidates` only (product online + photo + in stock, or active service; new < 7 days never shared first, then never shared, then shared > 14 days ago, then the oldest share; mixed daily by `md5(id || day)`, shop local day). The app reads `daily_pick` (same pick for the whole team) and falls back to `localDailyPickOrder` when it is missing; « Un autre » skips for the day on the phone only.
- Card `DailyPickCard` (`buyer_app/lib/partner/daily_pick.dart`) on top of the online products list, or of the services list for a business without products — never both. Every share from the app (card, product / service « Partager ») goes through `record_offer_share` → `offer_shares` (RLS without policy): it drives the rotation and is the usage measure. `ProductShare.share` returns false when the sheet was dismissed: record nothing then.
- `send_morning_summaries()` (pg_cron, every 15 min) sends between 8:00 and 10:00 shop time, once per business per day (`shop_morning_summaries`), to `partner_push_devices` of owner/admin/manager not opted out (`set_morning_summary`, per account AND business: switch in the partner Notifications screen and on the web `/settings?section=notifications` — `MorningSummarySection`, `services/supabase/morning-summary.ts` — the only way for app 1.3.0 users), only when `shop_takes_orders`. Text = `renderer/lib/morning-summary.ts` (shop-alert kind `morning_summary`, tag `shop-matin-<business>`, app only): yesterday's sales (same rule as `partner_dashboard`, amounts only to `view_analytics` via `_user_can`), work waiting, the « À la une » item.
- No sale for 14 days: `_morning_tip` replaces it with ONE action (`first_offer`, `add_phone`, `add_photo`, then `invite_clients` Tue/Fri, `share_pick` / `share_shop`), and the tap opens that screen. Frequency: daily for a business < 14 days old or still sharing; asleep (no sale nor share for 14 days) Monday + Thursday, Monday only if no team phone was seen for 30 days.
- Push links must ALSO work on installed app versions (1.3.0; iOS releases wait for review) — `pickLink` / `openShopLink` in `morning-summary.ts`, parsed by `PartnerAlert.fromUri`: « À la une » = the item's direct link + `a_la_une=1` (`/boutique/<business id>?produit=<id>&a_la_une=1`; 1.3.0 opens the public sheet with « Partager », new versions the partner card); tips = `/partenaire/livraisons?business=<id>&ecran=catalogue|ma-boutique|inviter` (1.3.0 opens the space WITHOUT changing tab; any unknown `/partenaire/<x>` reads as « rendez-vous » there, which unlocks an onboarding shop's nav and opens Atelier). So tip texts say where to act (« Ma boutique », menu « Inviter mes clients »). Never send a new `/partenaire/<path>` to old versions.
- Rotation without recorded shares (1.3.0 shares from the public sheet): an item proposed by the summary on one of the 3 PREVIOUS days goes last (`shop_morning_summaries.pick_id`); the same day doesn't count, so the card shows what the push announced.

### Expired subscription: open orders can be finished, no new ones (migration 253)

- `shop_takes_orders(business)` = same rule as the access to the space (`get_my_subscription` + `getEffectiveStatus`): change them together. BEFORE INSERT triggers refuse an online order, a public service request or an appointment request (hint `shop_closed`, message WITHOUT a code: installed app versions would show it, and never saying why). Shop pages announce it before the cart is filled (web `closed`, app `ShopClosedBanner`); an unknown answer = open, the server decides.
- Still open when expired: web `/orders` and `/mes-livraisons` only (`isOpenWhenExpired`, `renderer/lib/expired-access.ts`; everything else → `/billing`, which links to them), app « Terminer mes commandes en cours » on the expired screen. Work orders are not included.
- Prices refused with `PRIX_MODIFIES`: the client is shown each « old → new » price (`cartChanges` web, `Cart.refresh` / `priceChangeLines` app).

### Cash held by livreurs (migration 219)

- `livreur_cash_entries` (no direct access, RPC only) = ledger: `collected` (trigger `trg_payments_livreur_cash`, cash payments recorded BY the assigned livreur's account only — a payment recorded by the shop means the shop has the money), `declared` (migration 220: the livreur said mobile money / card — not owed, shown to the shop « à vérifier »; `requalify_livreur_payment`, owner/admin/manager, turns it into cash owed AND fixes `payments.method`), `remitted`, `corrected` (no money received: reason required, owner/admin/manager). Balance = collected − remitted − corrected (− `fee` + `paid`, migration 229); sign rule in ONE place, `_livreur_cash_signed`. It survives order deletion and follows the account (`link_livreur_account`). While it is not 0, the `livreurs` row can be neither deleted nor linked to another account (triggers).
- `settle_livreur_cash(livreur, amount, balance shown, reason?)`: refused if the balance changed since it was displayed (double tap, other device). The livreur gets a push (`livreur_cash`) as a receipt. UIs: app `lib/partner/livreur_cash.dart` (drawer « Argent des livreurs », livreur space), web `LivreurCashDrawer` (`/livreurs`, `/mes-livraisons`).
- Cash register: expected cash = opening + cash sales − refunds − collected by livreurs + remitted during the session + `deposits_cash` − `returned_cash` (`close_cash_session`, web `expectedCashOf`). Change both together. `total_cash` only covers orders created AND paid in the session; `deposits_cash` (migration 222) = cash received on a pending order or an order of an earlier session (not the cash still held by a livreur), `returned_cash` = cash received before the session on an order cancelled during it (`orders.cancelled_at`, set by trigger). A counter deposit is sent with `payment.method 'partial'` (keeps the order pending) AND a `payments` line with the real method; a stored `partial` (older deposits) counts as cash. Cash of refunded orders is INCLUDED in `total_cash` (the refund is subtracted separately, migration 220). `cash_sessions` is read-only for clients and hidden from livreurs: write through the RPCs.
- Work orders (`service_orders`) in the register: each payment counts on ITS day and method (`service_order_payments`; the workshop stores mobile money as `mobile`, not `mobile_money`). Settled in the session → `_session_service_sales` (`total_sales` = whole amount, per-method totals = only what was received in the session); not settled yet → `deposits_cash`; cancelled in the session → `returned_cash` for cash received before it. `pay_service_order` records at most the amount due (change handed back is not income) and is limited to the business's team.

### Delivery fees kept by the livreur (migration 229)

- Setting PER LIVREUR, `livreurs.keeps_delivery_fee` (off by default; a shop can mix salaried and per-delivery livreurs; written by owner/admin/manager only — RLS, never by the livreur; web: livreur form in `/livreurs`, app: « Argent des livreurs › <livreur> », whose list therefore includes active livreurs without entries): the whole `orders.delivery_fee` goes to the livreur. Ledger kind `fee`, one per order, written by `trg_orders_livreur_fee` when the order becomes `delivered` (setting read at that moment, never retroactive; nothing for a free or failed delivery; kept if the order is refunded or cancelled afterwards). It does not depend on who was paid nor on the livreur having an account.
- The balance can be NEGATIVE = the shop owes the livreur (order prepaid or collected by the shop): deducted from his next cash, or paid with `pay_livreur(livreur, amount, balance shown, 'cash' | 'mobile_money')` → kind `paid`, push receipt. Every screen showing a balance must handle both signs (« À recevoir » / « À payer », livreur: « À remettre » / « La boutique vous doit »).
- Cash register: `livreur_remitted` is NET of what was paid in cash to livreurs (shown as « Payé aux livreurs » when negative); the expected-cash formula is unchanged.
- Accounting: `sync_livreurs_accounting` (SQL, called by « Synchroniser »; `source 'livreur'`, `source_id` = `livreur_cash_entries.uid`). 571 = drawer + livreur balances, so a fee = 612 / 571, a cash payment or a remittance = no entry, a mobile money payment = 571 / 576, a correction (`corrected`, money never received) = 658 / 571 (migration 243).

### ELM livreur profile (migration 230 — step A of « one livreur, several shops »)

- `livreur_profiles` = ONE profile per livreur account (`user_id` unique), with an ELM code `LV-XXXXXX` (32 unambiguous signs, `_new_livreur_code`) to give to a shop or a client. Read: the livreur himself, or members of a shop where he is a livreur; no direct write (`update_my_livreur_profile`, `my_livreur_profile` → code + active shops).
- `livreurs` rows stay PER SHOP = the shop ↔ livreur links: name given by the shop, `is_active`, `keeps_delivery_fee`, cash ledger (219/229 — a debt to shop A never offsets shop B). `livreurs.profile_id` follows `livreurs.user_id` ONLY when that account is a `livreur` member of the shop (the shop writes `user_id` itself: an arbitrary id must neither create a profile nor expose one) — triggers `trg_livreurs_sync_profile` + `trg_business_members_zlivreur_profile`, never set it by hand. Shops read profiles through `_can_read_livreur_profile` (SECURITY DEFINER: `bm_select` only shows the active business's members); other livreurs of the shop can't.
- Never show a livreur the orders of a shop he is not linked to (no « all ELM orders » pool): client names, addresses and positions stay per shop.
- Code shown: web `/livreurs` (per card), `/mes-livraisons` (header), app `LivreurHome` › « Mon code livreur ».
- Step B (migration 231): « Mes livraisons » lists ALL the livreur's shops in one read, `livreur_my_deliveries()` (SECURITY DEFINER — never switch `x-business-id` shop by shop to read them, concurrent loads returned empty lists), with a shop filter (web `?boutique=`, app chips; no « Toutes » and one shop at a time when the RPC is missing). « À prendre » and the cash account stay per shop (`livreur_claimable_orders` / `livreur_cash_statement` called per shop; the 3-orders limit is per shop). Realtime on the web only covers the active business (RLS): other shops refresh with the 1-min poll.
- Linking by code: a shop (owner/admin/manager) calls `request_livreur_link(business, code)` (web `/livreurs` › `LivreurLinkByCode`; 20 / shop / 24 h, valid 7 days, the shop only sees « Prénom N. » before the answer); the livreur gets a push (`shop-alert` kind `livreur_link`, all his `partner_push_devices`) and answers in « Mes livraisons » (`my_livreur_link_requests`, `answer_livreur_link_request`): accepting inserts the `business_members` row (role `livreur`; never changes an existing role → `DEJA_MEMBRE`), the 204/230 triggers create the sheet + profile link. `livreur_link_requests` has RLS without policy.
- Step C (migration 232), livreur chosen by the client: at checkout (delivery) « J'ai mon propre livreur » + his code (app `CheckoutScreen` / `normalizeLivreurCode`, web `BoutiqueClient.tsx`) → `order_data.livreur_code`. `create_boutique_order` checks the code BEFORE creating the order (`CODE_LIVREUR_INCONNU`), refuses cash (`PAIEMENT_AVANT_LIVREUR_CLIENT`: a livreur who is not the shop's never collects for it), then sets the shop's `delivery_fee` to 0 (settled between client and livreur) and `orders.client_livreur_*` (`status` pending → raised / declined → assigned, or dismissed by the shop). The clients send no `delivery_fee` in that case. The livreur is alerted (`livreur_client`), answers ✋ / refuse in « Mes livraisons » (`livreur_client_requests` — first name, address, no phone —, `respond_client_livreur`); the shop gets `client_livreur` and, once the order is PAID and the hand raised, « Confier à … » (`assign_client_livreur`) or « Livrer avec mes livreurs » (`dismiss_client_livreur`) — web `OrderDeliverySteps`, app `_ClientLivreurCard` in `orders_tab.dart`.
- Guest livreur: `assign_client_livreur` reuses the livreur's sheet if he is in the team, otherwise creates a `livreurs` row with `is_guest = true`, inactive, WITHOUT team membership (only through that RPC: guard `trg_livreurs_guest_guard`). He sees only the orders entrusted to him (`livreur_my_deliveries`, `guest` flag → shop added to his filter without « À prendre » nor cash), and only does the delivery steps. Lists of the shop's livreurs hide guest rows (`getAllLivreurs`).
- Step D (migration 233), livreur account by PHONE, no email: « Espace partenaire › Connexion livreur par numéro » (`LivreurPhoneLoginScreen`, `PartnerSession.sendLivreurCode` / `verifyLivreurCode`: Supabase Auth phone OTP on the PARTNER client — unlike 201, this session IS the account). `PartnerScreen` treats an account without email as a livreur (`_isPhoneAccount`) and calls `livreur_phone_sign_in(p_name)` at every load: first time `NOM_REQUIS` → `_LivreurNameForm`, creates the `public.users` row (no email → `handle_new_user` didn't) + profile, stores `livreur_profiles.verified_phone` = the PROVEN number (`_auth_confirmed_phone`), then attaches waiting orders. `LivreurHome` works with zero shops (code shown in the empty state). The web `/login` is email-only: phone livreurs use the app. Whoever gets the SIM gets the account (same risk as 201).
- Client inviting a livreur who has no app yet: checkout « J'ai mon propre livreur › Pas encore l'appli » → `order_data.livreur_phone` + `livreur_name` (same rules as a code: prepaid, no shop fee); the order waits with `client_livreur_status = 'invited'` + `orders.client_livreur_phone`, and the client sends `livreurInviteMessage` by WhatsApp (app: opened right after the order, `checkout_screen.dart`; web: « Inviter … sur WhatsApp » button on the confirmation page, kept per order token in sessionStorage by `rememberLivreurInvite` — a window opened after an await is blocked by browsers, and leaving before the confirmation would lose the delivery code). Only a VERIFIED number attaches it (`_attach_invited_orders`, 7 days → `pending`, alert 232); a number already verified gets it at once, and the client is never told whether the number has an account.
- Livreur push devices: `partner_push_devices` keeps ONE shop per phone (205), so a livreur's phone is also registered for his ACCOUNT, `livreur_push_devices` (`register_livreur_push_device`, called first by `LivreurHome._registerAlerts`; removed by `unregister_partner_push_device`). Every livreur recipient function goes through `_livreur_user_tokens`; alerts are gated by `_livreur_has_device`.

### Store rating of the buyer app

- `AppRating` (`buyer_app/lib/services/app_rating.dart`, package `in_app_review`): the store's own review dialog, asked after a SUCCESS seen on the phone — online order « Livrée / Retirée » (`OrderDetailScreen`, « Mon espace »), service « Terminé / Payé » (`TrackingScreen`) — from the 2nd success, at most every 120 days and once per launch. When the shop review form is still open, the app waits until it is sent (never two dialogs on top of each other). Only the order / tracking screens ask (`AppRating.noteSuccess`); « Mon espace » only records (it can't tell whether the shop review is pending). Only a success SEEN IN PROGRESS on the phone first (`AppRating.noteOpen`: order placed at checkout, or shown open in « Mon espace » / its screen; service shown « En attente / En cours ») can ask, and gets ONE chance (`app_rating_pending`, expires after 30 days — `AppRating.pendingFor`): reopening an order already handled never asks; restored history, purchases of linked shops and a `/track` link opened when already done only count toward the 2nd success. Recording runs unawaited from the screens and never throws (`_serialized` fallback).
- Store rules: never ask « do you like the app? » first, never reward a rating, never put `requestReview` behind a button (the store may show nothing). The drawer's « Noter l'application » opens the store listing (`openStore`).
- Only for store installs (`AppRating.isStoreInstall`: iOS, or Android installed by Play / `ELM_DISTRIBUTION=play`): not with the site APK. Keys are a SHA-256 fingerprint of the order's client token (else its id, for linked-shop purchases) / of the tracking token (`AppRating.orderKey`, `serviceKey`) — never the token itself (migration 220).

### Recent and favorite shops out of the directory (migration 237)

- Recents and favorites live on the phone; the home screen asks `directory_visibility(ids)` at each load (`HomeScreen._checkVisibility`). Same conditions as `list_directory_businesses` (listed, not suspended, organization not blocked, an active product / service for that kind of visit): change both together.
- Out of the directory → HIDDEN, not forgotten (`LocalStore.hiddenVisits`, key `kind:id`; it comes back if the shop does). Id missing from the answer = deleted → forgotten (`forgetBusinesses`). No answer (offline, migration missing) → nothing changes.

### No order on one's own shop (migration 240)

- A shop's team (owner and every member role EXCEPT `livreur` — a livreur is also a client) never places an online order, a public service request or an appointment request on that shop. Server: `_assert_not_own_shop`, called by BEFORE INSERT triggers `trg_orders_no_self_order` (`source = 'boutique'`), `trg_service_orders_no_self_order` (`source = 'public'`) and `trg_appointments_no_self_order`, refuses (hint `own_shop`) when the signed-in caller is in the team (web page opened next to the dashboard) or the client phone is the shop's `phone` / `phone2`. The buyer client is anonymous, so the app also checks the phone's partner account: `PartnerSession.isTeamMemberOf` (list saved by `PartnerScreen._loadBusinesses`, cleared at sign-out) blocks `CheckoutScreen`, `ServiceRequestScreen` and `AppointmentRequestScreen` with `ownShopMessage` (`withoutOwnShopCode` strips the server code). A counter sale goes through the POS.

### Buyer app home for a livreur or a shop team

- A shop TEAM account (owner/admin/manager, or staff with gestion rights) gets its partner space as the app home too: `PartnerSession.teamHome` (pref `partner_team_home`, written by `_loadBusinesses` via `setTeamHome`, read ONLY at launch by `loadLivreurOnly` — never switches the home while the space is in use), `PartnerSession.partnerHome` = livreur or team. The bottom of the partner menus then offers « Voir les boutiques ELM » (`partnerDirectoryLabel`, `PartnerScreen._openShops` → `partnerBrowsing`); the header « Ma boutique » button brings it back. `livreurBrowsing` is now `partnerBrowsing`.
- « Is there a screen behind? » = `hasScreenBehind(context)` (`partner_drawer.dart`), never `Navigator.canPop()`: it is also true while the drawer is open, and the way back then did nothing.
- « Mes livraisons » has three tabs, À prendre / À livrer / Livrées with counts (`LivreurTab`), opened on « À livrer »; shop/client requests, cash and search stay above them. `livreurAutoTab` moves off an empty tab only before the livreur picked one, or during a search.

- A livreur-only account signed in on the phone gets « Mes livraisons » as the app HOME, not the directory: `PartnerSession.livreurOnly` (saved flag + saved session, read in `main()` before the first screen, updated by `_loadBusinesses`, cleared at sign-out) makes `HomeScreen` render `PartnerScreen` as the first route. `HomeScreen` stays the host of links, notification taps and update checks. A partner alert must not push a second `PartnerScreen` on top of it (`_livreurAlert`).
- A livreur is also a client: « Commander dans une boutique » (LivreurHome menu, `onOpenShops`) sets `PartnerSession.livreurBrowsing` (in memory only) and HomeScreen shows the directory instead; back, the « Mes livraisons » button, the drawer « Espace partenaire » or a partner alert return to the deliveries.

### Client base fed by orders (migration 234)

- One phone number = one client per business: `clients.phone_normalized` (`normalize_phone`, set by trigger `trg_clients_phone_guard`), which refuses a new client or a phone change to a number another client already has (`CLIENT_EXISTE`, hint `client_phone_exists`). Older duplicates stay editable as long as their number doesn't change. The web form warns while typing (`clientWithPhone` / `normalizeClientPhone` in `services/supabase/clients.ts`, same rule as the SQL).
- Every order (`trg_orders_feed_clients`) and work order (`trg_service_orders_feed_clients`) with a phone creates the client if the number is unknown (`_client_from_contact`); a known client is left untouched. Never blocks a sale (errors → `RAISE WARNING`). Don't upsert clients from the browser.
- Same rule for livreurs (migration 235): `trg_livreurs_phone_guard` refuses a livreur sheet whose number is already another sheet's of the shop, inactive ones included (`LIVREUR_EXISTE`, hint `livreur_phone_exists`); guest sheets (`is_guest`) and the empty-phone sheets created by the 204 trigger are not checked. Web warning while typing: `livreurWithPhone` (`services/supabase/livreurs.ts`). `normalizePhone` (`services/supabase/clients.ts`) is the JS copy of `public.normalize_phone`.

### Dashboard and expenses in the partner app (migration 236)

- Drawer « Gestion » of the partner space: « Tableau de bord » (`lib/partner/dashboard_screen.dart`, RPC `partner_dashboard(business, start, end exclusive)`) and « Dépenses » (`lib/partner/expenses_screen.dart`, `list_expenses` / `record_expense` / `delete_expense`).
- Rights are checked server-side for the GIVEN business by `_member_can(business, permission, default roles)` = `checkPermission` of `renderer/lib/permissions.ts` (override in `member_permission_overrides`, else role) + `_business_has_feature`: dashboard `view_analytics`, expenses `view_depenses` (module expenses or comptabilite), amount « Ventes − dépenses » `view_financials`, add `manage_expenses`, delete `delete_expense`. Fields the user may not see come back `null`. The app reads the same rights per business with `my_gestion_access()` (migration 239, `GestionAccess`; role defaults `GestionAccess.fromRole` only when the server doesn't answer): a `staff` member who was granted one of them gets a reduced partner space, `GestionHome` (`lib/partner/gestion_home.dart`: Tableau de bord, Dépenses only — products, orders, « Ma boutique » stay owner/admin/manager); livreurs never.
- Period « Cette semaine » (web Analytiques and app) = Monday to today, compared with the same days of last week (`resolvePeriod`, `StatsPeriod.thisWeek`).
- Sales = same rule as `getAnalyticsSummary` (paid orders by `created_at` + `paye` work orders by `paid_at`). Expenses = manual journal entries with a 6xx debit, like `/depenses`; `record_expense` writes entry + lines in one transaction (used by the app AND the web `/depenses`, `recordExpense` / `deleteExpense` in `services/supabase/accounting.ts`); accounts only in `_expense_category` (SQL), always a 6xx debit — every expense screen and `delete_expense` only see 6xx debits (« Impôts / Taxes » = 647, never 444, migration 243); the category ids/labels are repeated in `EXPENSE_TYPES` (web) and `expenseCategories` (app). The linked vehicle goes in `journal_entries.vehicle_id` — never `source_id` (unique index `je_biz_source_uidx`, used by the journal import).

### Wording of work orders (migration 223)

- Many users don't understand « ordre de travail » / « OT »: never write them in a screen, message or receipt. To the shop and its technicians say « travail / travaux » (« Nouveau travail », « Travaux terminés »), to the client « demande » (or « réparation », « prestation »). « Prestations » alone is the service catalogue, « Commandes » the product orders.
- The number keeps its `OT-0042` format (printed receipts, search). The API docs and the backoffice keep the technical term.

### Client token of online orders (migration 220)

- The token that proves « this is my order » (`get_boutique_order`, reviews, push registration) lives in `order_client_tokens` (RLS without policy), never in `orders.payment_token` (always NULL, moved by `trg_orders_hide_client_token`): whoever holds it can read the delivery code and post the review. Look an order up with `_order_id_by_token(token)`; never return the token to the shop or the livreur.
- A pending order whose total or delivery fee changes loses its automatic journal entry (`trg_orders_reset_journal_entry`); the next accounting sync rebuilds it.

### Journal entries of online and counter orders (migration 221)

- Built by `buildOrderEntries` (`domain/order-accounting.service.ts`, pure), inserted by `syncAccounting`. Each entry is dated the day it happened, whenever « Synchroniser » is clicked: the sale (`source 'order'`, `source_id` = order, order day, only the payments of that day, the rest in 411), each later payment (`source 'order'`, `source_id` = **payment** id, `paid_at` day, credits 411), the refund (`source 'refund'`, `refunded_at` day, prorated).
- Cancelled order: if the journal holds entries for it, one « Annulation » entry (`source 'refund'`, dated `orders.updated_at`, set by `cancel_order`) brings every account back to 0 — money received is considered given back to the client, from the account it came in. Cancelled before any sync: nothing is booked.
- A sale already in the journal is never rewritten: what it left in 411 tells which payments it contains. Insert payments and refunds BEFORE sales, otherwise an interrupted sync loses a payment for good.
- Anything that changes a booked payment or order amount must call `_reset_order_journal_entry` (drops the sale, its payment entries and a cancellation; the next sync rebuilds them, or nothing if the order is cancelled).

### Journal entries and points of the workshop (migration 224)

- `sync_service_orders_accounting` (SQL, the only place of the rule; the web just calls it after each payment and from « Synchroniser »): a deposit = its own entry (`source 'service_order'`, `source_id` = **payment** id, its day and method, credits 419); the sale = whole amount in 7065 on the day it is settled (`source_id` = work order), taking the deposits back from 419; a cancellation reverses what the journal holds (`source 'refund'`). An already booked sale is rebuilt only if its amount or date changed.
- Loyalty points are a discount (7091), never cash. Points + money go through `pay_service_order_with_points` (one transaction): never redeem the points from the client, then pay separately — the value of the points must exist as a `loyalty` row in `service_order_payments`, otherwise the order stays unpaid.
- Cancelling an order or a work order gives the used points back, whatever the path (triggers `trg_orders_return_points` / `trg_service_orders_return_points`, migration 225): an `adjust` row linked to the order balances the `redeem` one. Earlier cancellations were caught up by migration 226. Not for refunds (given back in money). `adjust` rows come only from there: « Échangé » = `redeem` + `adjust`.
- Lines of a work order are changed only through `update_service_order_items(order, items, seen total)` (migration 248, `updateServiceOrder`): lines + total in one transaction, refused if the total changed since display (hint `service_order_changed`), below the deposits received (`below_paid`), or if the AMOUNT of a paid / cancelled work order would change (`service_order_closed` — labels may still change). It never writes `paid_amount`: that column follows payments only.
- A paid or cancelled work order is closed: its status never changes again (trigger `trg_service_orders_closed_guard`, migration 227, error hint `service_order_closed`, API 409). Cancel it only as the screen showed it (`cancelServiceOrder(seen)`, app `setServiceOrderStatus`: status and paid amount must still match), otherwise a deposit received meanwhile counts as given back without anybody being told. Same rule for orders: `cancel_order(p_order_id, p_seen_paid)` (migration 228, hint `order_changed`).

### Restaurants in the app and opening hours (migration 264)

- `businesses.opening_hours` (PUBLIC, NULL = not set: nothing shown, nothing refused): ISO day `"1"`…`"7"` → 1 to 3 ranges `{from, to}` in `HH:MM`, missing day = closed, `to` <= `from` = ends the next day, equal = 24 h. Never store `{}` (it would mean « always closed »). Edited in the app (« Ma boutique › Horaires d'ouverture », `opening_hours_screen.dart`) and on the web (Settings, `OpeningHoursField`).
- Same rule in three places, all in minutes since Monday 00:00 in the SHOP's local time: `_shop_open_at` (SQL), `buyer_app/lib/models/opening_hours.dart`, `domain/opening-hours.ts` — change them together (the Dart and TS tests share their cases). The app has no timezone database: it reads the computed column `utc_offset_min` (function on the `businesses` row).
- Outside the hours: a RESTAURANT (`_is_restaurant`: `type` or `types`) refuses online orders (trigger `trg_orders_within_opening_hours`, `source = 'boutique'` only, hint `shop_hours`, 10 min tolerance after closing and 5 min before opening); any other shop still takes them and the pages say it will be handled at opening. Service requests and appointments are never refused for that reason.
- Directory filter `p_kind = 'restaurant'`; `'boutique'` leaves out restaurants that sell nothing else (still in « Tout », also on installed versions). Copy `list_directory_businesses` from 264 for the next change. App signup choice « Restaurant » → sector `restaurant`.

### Takeaway & counter deliveries (`/commandes-emporter`, migration 228)

- `orders.status` is the PAYMENT status only (`pending` / `paid` / `cancelled` / `refunded`, CHECK). Preparation = `orders.ready_at` (`mark_order_ready`), handover = `delivery_status` (`confirm_order_delivery`). `orders` has no `items` nor `order_number` column: embed `order_items`, reference = first 8 characters of the id. The page shows today's orders + yesterday's not handed over yet (late-night restaurants).

### Link previews and Google (`renderer/lib/share/`)

- Every public page that people share sets `openGraph` AND `twitter` through `shareMetadata` / `appShare` / `shopMetadata` (`lib/share/metadata.ts`): Next replaces the parent's whole object, so a page giving only a title loses its image. Merchant pages use `ELM_CARD`, buyer pages `APP_CARD`. Personal pages (`/track`, confirmation) are `noindex` and show nothing of the order.
- Images = `/apercu/<kind>/<id>/<version>.jpg` (`app/apercu`, drawn by `lib/share/card.tsx`), outside `/api` because `robots.txt` blocks it. The version is a hash of what the card shows (new price = new URL, so WhatsApp fetches it again); raise `DESIGN` after changing the drawing. JPEG on purpose (heavy PNG = no preview on WhatsApp); photos only from our Supabase storage, PNG/JPEG (webp → logo). `next/og` fails on Windows (« Invalid URL »): cards can't be seen in local dev, only on Vercel.
- A direct link (`?produit=` / `?prestation=`) is rewritten by `next.config.js` to a twin page (`boutique/[businessId]/produit/[productId]`, `services/[businessId]/prestation/[serviceId]`) for its own preview; the browser URL doesn't change. Never read `searchParams` in these pages (breaks the static export).
- `sitemap.ts` lists the directory's shops; a shop out of the directory is `noindex`.

### Service layer pattern

All Supabase queries live in `services/supabase/*.ts`. These files use the browser-side supabase client with RLS applying to all queries.

**`database.types.ts` is up to date.** All service files use proper typed patterns — no `const db = supabase as any` or broad `as any` casts. To regenerate types after a schema change:

```bash
npx supabase gen types typescript --project-id <your-project-id> > services/supabase/database.types.ts
```

**Typing patterns for service files** — Supabase v2's `RejectExcessProperties<T>` constraint means `Record<string, unknown>` does NOT work as an insert/update payload. Use these patterns:

```ts
import type { TablesInsert, TablesUpdate, Json } from './database.types';

// SELECT — DB shape doesn't match local interface (nullability, enum strings, etc.)
return (data ?? []) as unknown as LocalType[];
return (data ?? null) as unknown as LocalType | null;

// INSERT / UPSERT
.insert(payload as unknown as TablesInsert<'table_name'>)

// UPDATE
.update(patch as unknown as TablesUpdate<'table_name'>)

// JSON columns (documents, metadata, inspection fields)
documents: localArray as unknown as Json

// Optional RPC params: DB-generated types use `string | undefined`, NOT `string | null`
p_optional_param: value ?? undefined   // NOT value ?? null
```

Do not use `const db = supabase as any` — it defeats all type safety on every downstream call.

### REST API (`/api/v1/*`)

External API key authentication. All routes:
- Import `validateApiKey`, `getApiKey`, `handleAuthError` from `renderer/lib/api-v1-auth.ts`
- Use `export const runtime = 'nodejs'`
- Return CORS headers via `corsHeaders()`
- Require a scope (e.g. `read:products`, `write:orders`)
- Automatically enforce subscription validity (402 if expired)

## Supabase security model

The app uses two distinct Supabase clients depending on context:

| Client | Key | Where | RLS |
|---|---|---|---|
| Browser client (`services/supabase/client.ts`) | `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Renderer, service layer | Enforced — isolates data per `business_id` |
| Admin client (`getSupabaseAdmin()`) | `SUPABASE_SERVICE_ROLE_KEY` | `app/api/*` server routes only, after authenticating the caller | Bypassed — use only when RLS would block legitimate access |

**Rules:**
- `SUPABASE_SERVICE_ROLE_KEY` never appears in any file under `renderer/app` except inside `app/api/` route handlers (server-only)
- All tables have RLS enabled — `business_members` is the source of truth for which user can access which business
- When writing new API routes, always validate the API key first (`validateApiKey`) before touching any data

## Business type UX contracts

Each module serves a different operator with a different mental model. Match the UX to the context.

| Module | Route | UX contract |
|---|---|---|
| **Caisse / POS** | `/pos` | Speed above all. Large tap targets. No confirmation dialogs on the payment path. Works one-handed. Offline-capable. |
| **Restaurant** | `/restaurant` | Visual floor plan is the primary view. Table status readable at a glance via color. Real-time updates without manual refresh. |
| **Hôtel** | `/hotel` | Availability timeline first. Guest lookup must be fast (search-as-you-type). Check-in/out is a guided flow, not a form. |
| **École / Élèves** | `/eleves`, `/classes`, `/bulletins`, `/scolarite` | Class → student hierarchy. Bulk actions for grading and fee collection. Parent contact info always one tap away. |
| **Atelier / Services** | `/services` | Kanban status board (attente → en_cours → terminé → payé). Technician assignment visible inline. Customer never has to call to check status. |
| **Revendeurs / Grossiste** | `/revendeurs` | Price tier and volume offers always visible alongside the product. Client hierarchy (revendeur → ses clients) must be navigable without going back to a list. |
| **Location de véhicules** | `/voitures`, `/location` | Availability calendar is the entry point. Contract generation is one action after selecting vehicle + dates. Return inspection is a checklist, not a free-text field. |
| **Juridique / Dossiers** | `/dossiers`, `/contrats`, `/honoraires` | Document-centric layout. Dossier status drives the visual hierarchy. Honoraires are calculated, never typed manually. |
| **Livraison** | `/livraison` | Article-by-article scan flow. Barcode scanner is primary input. Manual fallback always present. Progress shown as "X / N articles validés". |
| **Analytiques** | `/analytics` | Numbers are the hero — big, readable, no decoration. Date range selector always visible. Export available on every view. |

## UI/UX principles

Before implementing any screen, component, or feature, verify:

1. **Is it obvious?** — A first-time user should understand it immediately, no tooltips required
2. **Is it necessary?** — Remove anything that doesn't serve a clear user action
3. **Is it fast?** — Perceived performance matters; skeleton states over spinners, optimistic updates where safe
4. **Is it mobile-friendly?** — Design mobile-first; touch targets ≥ 44px, no hover-only interactions
5. **Does it reduce user effort?** — Default values, smart placeholders, one-tap actions

**Visual hierarchy**: one primary action per screen, supporting actions visually subordinate. Users should never ask "what do I do next?"

**Spacing & layout**: consistent internal rhythm. Cramped UIs feel unfinished; generous whitespace signals quality.

**Forms**: minimize fields. Inline validation, not on-submit. Labels always visible (no placeholder-as-label). Error messages say what to fix, not just that something is wrong.

**Navigation**: breadcrumbs or back buttons on every nested view. Active state always visible in sidebar/nav. Deep links should work (no state trapped in memory) — page tabs use `useUrlTab` (`renderer/hooks/useUrlTab.ts`, `?tab=`), not `useState`. Each business type's entry points live in `PRIMARY_NAV_BY_TYPE` (`renderer/lib/nav-config.ts`): the first accessible one is the landing page (`getDefaultRoute`), the first four form the mobile bottom bar.

**Trust**: loading states for every async action. Destructive actions require confirmation. Empty states explain why — not just "nothing here."

**Shared primitives (`renderer/components/ui/`)** — use these instead of hand-styling elements: `Button` (variants primary/secondary/danger/ghost, `loading` prop), `Input`/`Textarea`/`Select` (visible label + inline error), `Badge` (semantic `bg-badge-*`/`text-status-*` tones), `EmptyState` (icon + why-it's-empty + action), `Skeleton`/`SkeletonText`/`SkeletonCard`/`SkeletonRows` (`SkeletonRows` renders `<tr>`: inside a `<tbody>` only), `LoadingSkeleton variant="page" | "list"` (replaces a centered loading spinner), `Tabs` (pill tab bar — wire to `useUrlTab`). All are theme-safe (light + dark) by construction. Barrel import: `import { Button, Badge } from '@/components/ui'`.

**Touch and hover**: an action revealed on hover must stay visible without a mouse — `can-hover:opacity-0 group-hover:opacity-100 group-focus-within:opacity-100` (variant `can-hover` = `@media (hover: hover) and (pointer: fine)`, in `tailwind.config.ts`), never `opacity-0 group-hover:opacity-100` alone nor `sm:opacity-0` (tablets are `sm`). On touch screens `globals.css` gives icon buttons sized `p-0.5`/`p-1`/`p-1.5`/`w-6`…`w-8` a 44 px minimum. POS buttons are 44 px everywhere (`w-11 h-11` / `min-h-11`).

## Theming system

Theme tokens are CSS variables in `renderer/app/globals.css`. Dark mode is the default (`:root`). Light mode overrides via `[data-theme="light"]` on the `<html>` element.

**Always use semantic tokens — never raw Tailwind color classes:**

| Use | Instead of |
|---|---|
| `bg-surface`, `bg-surface-card`, `bg-surface-input` | `bg-slate-800`, `bg-slate-900` |
| `text-content-primary`, `text-content-secondary`, `text-content-muted` | `text-white`, `text-slate-400` |
| `border-surface-border` | `border-slate-700` |
| `text-status-success/warning/error/info` | `text-green-400`, `text-red-400` |
| `bg-badge-success/warning/error/info` | `bg-green-900/20` |
| `text-brand-400`, `bg-brand-600` | any hardcoded brand color |

Use `.theme-dark` class on a container to force dark mode tokens regardless of global theme (sidebar, POS header, landing pages, etc.).

Tailwind `dark:` follows the APP theme, not the OS (`darkMode` variant in `tailwind.config.ts`: dark unless under `[data-theme="light"]`, always under `.theme-dark`). When a raw color is unavoidable, pair it: `text-blue-700 dark:text-blue-400` — a `-300`/`-400` text color alone is unreadable on white.

Public pages that should always appear in light mode: add `data-theme="light"` directly on the outer `<div>`.

## Migrations are applied by the GitHub integration

- Every push to `main` runs, in PRODUCTION, each file of `supabase/migrations` whose number is not in `supabase_migrations.schema_migrations`, then deploys the changed Edge Functions declared in `supabase/config.toml`. Files up to 264 were marked as already applied without being run again.
- One number per file (`NNN_name.sql`): two files with the same number break the step. Check the numbers used by open branches too.
- Never edit a migration already on `main`: its number is in the history, so the new text never runs. Write a new migration.
- Never apply a migration of the repo with the MCP `apply_migration`: it records a timestamp instead of the file number, and every later push fails (« Remote migration versions not found in local migrations directory »). If one was applied by hand, insert its row with the file number: `INSERT INTO supabase_migrations.schema_migrations (version, name) VALUES ('NNN', 'name')`.
- The site (Vercel) and the migration go out at about the same time, in no fixed order: a migration must work with the site version just before it.

## Database functions: who may call them (migration 267)

- `EXECUTE` is granted to PUBLIC by default, so a new `SECURITY DEFINER` function is callable by any visitor with the public key, and it bypasses RLS. Business ids are public: they prove nothing. Every new one checks its caller for the GIVEN business (`_assert_order_access` = shop team without livreurs, `_member_can`, `_assert_superadmin`) and ends with `REVOKE EXECUTE … FROM PUBLIC, anon` unless visitors really need it. Internal helpers and jobs: also `FROM authenticated` (functions of the same owner and pg_cron still reach them).
- Traps that left functions open: `auth.uid() IS NULL` read as « the server » (a visitor has no uid either: test `auth.role() = 'service_role'`), `business_id <> get_user_business_id()` and `role NOT IN (…)` (NULL passes the test: use `IS DISTINCT FROM` or the helpers above).
- Links with a token (`/track`, `/tech-service`, migration 268): the token is checked by an RPC (`get_public_tracking(token)`…), never by a public read policy on the table: a policy cannot see which token the visitor holds, so « a valid link exists » lets anyone list the rows. These pages therefore have no Realtime: they re-read with `useRefreshWhileVisible` (20 s).
- Contracts (`/c/<token>`, migration 271): visitors touch neither `contracts` nor the files. Everything goes through `/api/public/contracts/[token]` (`services/supabase/contracts-public.ts`), which checks the token at each step; files are sent with signed upload URLs. Bucket `contracts`: the team reaches only the files of its own shop, found from the path (`_can_access_contract_file`: a new folder must be added there, otherwise uploads are refused). The bucket stays public by full URL: names must stay impossible to guess, and never add a public SELECT policy (it lets anyone LIST the files).
- Legal files (bucket `dossier-files`, migration 272): PRIVATE bucket, opened only with signed URLs (`getSignedUrl`), path `<business>/<dossier>/<file>` checked by `_can_access_dossier_file`. Clients send documents from `/upload/<token>` through `/api/public/dossiers/[token]` (they never read anything). Public pages with a token share `services/supabase/token-route.ts` (`callTokenRoute`, `uploadToTarget`). `get_public_tracking` returns only what the page shows of a legal file: never the whole row (opponent, judge, notes).
- `decrement_stock`, `increment_coupon_uses`, `sync_accounting`, `update_payment_transaction_status` are server-only: never call them from the browser.

## Supabase: mandatory GRANTs on new tables

Every new table or view must include explicit grants (required as of May 2026):

```sql
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.your_table TO authenticated;
GRANT ALL ON TABLE public.your_table TO service_role;
GRANT EXECUTE ON FUNCTION public.your_fn() TO authenticated, service_role;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
```

See `supabase/migrations/085_explicit_grants.sql` for the baseline.

## Environment variables

| Variable | Where used |
|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Renderer + services (client) |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Renderer + services (client) |
| `SUPABASE_SERVICE_ROLE_KEY` | API routes only (never expose to client) |
| `ELECTRON_BUILD=1` | Switches Next.js to static export mode |
| `ANDROID_SHA256_CERT_FINGERPRINTS` | `/.well-known/assetlinks.json` (Android App Links + passkeys of the buyer app) — Play Console app-signing + upload key SHA-256, comma-separated; also the accepted Android origins of `/api/client-app/passkey` |
| `CLIENT_PASSKEY_RP_ID` | Optional, default `www.elm-app.click` — WebAuthn relying party of the client-account passkeys (`renderer/lib/client-passkey.ts`). Must match `PASSKEY_RP_ID` in `buyer_app/tool/configure_platforms.py`; changing it invalidates every existing passkey |
| `NEXT_PUBLIC_ANDROID_DOWNLOAD_URL`, `NEXT_PUBLIC_IOS_APP_STORE_URL` | `AppDownloadBanner` at the top of `/boutique`, `/boutique/[id]`, `/services/[id]`, `/track/[token]` on phones (+ Safari Smart App Banner). Android uses `ANDROID_INSTALL_URL` (« Google Play » button: `/telecharger` while `PLAY_IS_CLOSED_TEST`, then the Play listing), iOS the App Store listing (id6822231983) — the variables only override them; the printable poster (`renderer/lib/app-poster.ts`) always points Android to `/telecharger` (stable printed URL); also used by the « Application mobile » section of the landing page |
| `NEXT_PUBLIC_ANDROID_PLAY_URL` | Main button of `/telecharger` on Android (`PLAY_STORE_URL` in `renderer/lib/mobile-app.ts`). Defaults to the closed-testing opt-in link (`PLAY_CLOSED_TEST_URL`) — switch the default to `PLAY_LISTING_URL` (`details?id=com.elmapp.mobile`) at public release. The APK stays available below as a fallback |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | `renderer/lib/fcm.ts` — push notifications to the buyer app, sent by `/api/client-push/notify` alongside Web Push |
| `CLIENT_PUSH_WEBHOOK_SECRET` | `/api/client-push/notify` — authentifie l'appel du trigger `trg_service_orders_client_app_created` (migration 178, pg_net) qui envoie « Ordre enregistré » aux apps liées. Même valeur que le secret Vault `client_push_webhook_secret` (+ `client_push_notify_url`) |
| `LOOV_API_KEY`, `LOOV_WEBHOOK_SECRET` | `renderer/lib/loov.ts` — subscription payments by mobile money (only Wave SN enabled — `enabled` flag in `renderer/lib/loov-operators.ts`) from `/billing`, via `/api/billing/loov/*`; webhook `/api/webhooks/loov` activates the subscription (`apply_subscription_payment`, migration 167). Optional `LOOV_API_URL`, `LOOV_CALLBACK_URL`, `LOOV_PAYIN_PROVIDER` (`paydunya` / `pal`) |
| `NEXT_PUBLIC_WHATSAPP_SHARED_NUMBER` | Official ELM WhatsApp number of the shared hub (Settings › WhatsApp: shown to the shop, « Tester », order QR code `wa.me/<number>?text=<routing code>`). Falls back to `+221 33 867 00 00` |
| `ELECTRON_DEV=true` | Forces dev mode in Electron |

## CI/CD (`.github/workflows/`)

- `playwright.yml` — runs `yarn playwright test` on every push/PR to `main`.
- `release.yml` — triggered by pushing a `v*` tag: builds Windows/macOS/Linux Electron installers in parallel, then publishes a single GitHub Release. Desktop only.
- `mobile-android.yml` / `mobile-ios.yml` — build and publish the **Flutter** buyer app « ELM Boutique » (`buyer_app/`, store id `com.elmapp.mobile`), triggered by a `mobile-vX.Y.Z` tag (or manually). Native folders are not committed: CI runs `flutter create` then `buyer_app/tool/configure_platforms.py` (app id, release signing, display name, deep links, iOS push when `IOS_PUSH_ENABLED`). Android → signed **APK outside the Play Store**, uploaded to the public Supabase bucket `app-releases` (+ `android/latest.json` with a SHA-256 per ABI and optional `min_version` = forced update — input `min_version` or `ANDROID_MIN_VERSION`; read by `/telecharger` and by `buyer_app/lib/services/update_service.dart`, which checks on launch + resume, downloads the APK of the device ABI and opens the Android installer via `ota_update` — FileProvider/permission/desugaring added by `configure_platforms.py`; Play upload via `play_track` (app is in Play closed testing) — the AAB is built after `configure_platforms.py android-play` (strips the installer permissions/FileProvider: Play forbids self-update) with `--dart-define=ELM_DISTRIBUTION=play`, and a Play install updates through Play In-App Updates (`in_app_update`), never through the APK); iOS → fastlane (`buyer_app/ios/fastlane/Fastfile`) uploads to App Store Connect and submits for review. Version name comes from the tag, build number from `github.run_number`. Secrets are listed in each file's header.

## Claude Code skills for this repo

Prefer these over ad hoc implementations — they encode this project's specific conventions: `api-route` (new `/api/v1/*` endpoint), `new-page` (scaffold a dashboard/backoffice page), `supabase-migration` (new migration file, incl. the mandatory GRANTs above), `debug-rls` (empty results / 401/403 troubleshooting), `theme-guide` (light/dark-safe UI).
