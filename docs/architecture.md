# StoryPals: MVP Architecture & Implementation Plan

**Book format:** 8×8" square · **Stack:** Flutter (iOS, Android, Web, macOS) · Supabase (Postgres, Auth, Storage, Realtime, Edge Functions) · Gemini on Vertex AI · US launch (COPPA) · Solo developer, evenings and weekends

> [!IMPORTANT]
> **Scope reality check.** You picked every optional feature. For one person working part-time, I've split them into **MVP core** (what you test with your son and 5–10 families) and **v1.1** (what you add before App Store launch). Everything you asked for is in the plan, but **print-on-demand, offline drafting and real-time co-editing come after the core loop is proven.** Each of them is a project of its own.

| Feature | Phase | Why |
|---|---|---|
| Parent account, child profiles, PIN | MVP | Foundation |
| COPPA consent | MVP | Legally required before any child data reaches AI |
| Create story (type + voice) | MVP | Core |
| AI writing helper (asks questions, never writes) | MVP | Your key differentiator |
| Consistent-character illustrations | MVP | Core, and the riskiest technically, so spike it first |
| Async turn-taking with one approved friend | MVP | Core |
| Parent dashboard + approvals | MVP | Required for safety |
| Publish + PDF export | MVP | The finished book is the payoff |
| Print-on-demand | v1.1 | Needs upscaling, payments, shipping |
| Offline drafting | v1.1 | Sync logic is a time sink |
| Real-time co-editing | v1.2 | Async gets you 90% of the value |
| Subscriptions | v1.2 | Monetize after retention is proven |

---

## 1. System architecture

```mermaid
flowchart LR
  subgraph Client["Flutter app (iOS, Android, Web, macOS)"]
    PM["Parent mode"]
    KM["Kid mode (PIN-locked)"]
    STT["On-device speech-to-text"]
    LDB["Local cache (drift/SQLite)"]
  end

  subgraph SB["Supabase"]
    AUTH["Auth (parents only)"]
    DB[("Postgres + RLS")]
    ST["Storage (images, PDFs)"]
    RT["Realtime (job status, turns)"]
    EF["Edge Functions (Deno/TS)"]
  end

  subgraph AI["Google Cloud Vertex AI"]
    GTXT["Gemini Flash (helper, moderation, scene prompts)"]
    GIMG["Gemini image model (reference-image editing)"]
  end

  EXT["Consent verification (Stripe card check or k-ID/PRIVO)"]
  PUSH["FCM / APNs (parent devices only)"]
  POD["Lulu Print API (v1.1)"]

  KM --> STT
  Client --> AUTH
  Client --> DB
  Client --> RT
  Client --> EF
  EF --> GTXT
  EF --> GIMG
  EF --> ST
  EF --> DB
  EF --> EXT
  EF --> PUSH
  EF --> POD
```

### Key architectural decisions

1. **Only parents are Supabase Auth users.** Children are rows in a `children` table and never have email or passwords. The device stays signed in as the parent, and "Kid mode" is a local UI mode where a child picks their avatar and enters a 4-digit PIN. The PIN is a convenience lock, not a security boundary. RLS always enforces access through the parent's `auth.uid()`.
2. **All AI calls go through Edge Functions.** API keys never ship in the app. The server enforces moderation, quotas and PII stripping.
3. **Use Vertex AI rather than the consumer Gemini API.** You get enterprise data terms (no training on your data) and a Data Processing Addendum, which you need for COPPA's third-party disclosure requirements.
4. **No child PII ever goes to AI.** Kid nicknames are replaced with placeholder tokens (`{{AUTHOR_1}}`) before any prompt is sent. Characters have their own fictional names.
5. **AI never writes into `pages.text`.** Only kid input (typed or dictated) can populate story text. The helper's output goes to a separate, ephemeral suggestion UI. This is enforced in the schema and in Edge Functions, so "kids remain the authors" is an actual guarantee.
6. **Long-running image generation uses a job queue.** Rows go into `generation_jobs`, and the client subscribes via Realtime to show "Painting your page..." progress.

---

## 2. Age bands (three groups)

All three bands share one codebase. An `age_band` on each child profile drives a config object.

| Setting | 5–7 | 8–10 (priority) | 11–13 |
|---|---|---|---|
| Primary input | Voice first, big buttons | Type + voice | Type first |
| Words per page (soft limit) | 10–30 | 30–80 | 80–200 |
| Helper style | Picture choices ("Is it day or night?") | Open questions | Craft tips (dialogue, pacing) |
| Pages per book | 6–8 | 10–12 | 12–20 |
| Reading support | Text-to-speech read-back | Optional | Off |
| Parent co-pilot prompt | Recommended | Optional | Off |

---

## 3. Flutter app architecture

### Packages

| Concern | Package |
|---|---|
| State | `flutter_riverpod` + `riverpod_generator` |
| Routing | `go_router` (deep links for invites) |
| Backend | `supabase_flutter` |
| Models | `freezed`, `json_serializable` |
| Local DB / offline (v1.1) | `drift` (with `sqlite3_flutter_libs`; WASM on web) |
| Voice | `speech_to_text` (uses platform recognizers) |
| Read-aloud | `flutter_tts` |
| PDF | `pdf` + `printing` |
| Images | `cached_network_image` |
| Secure storage | `flutter_secure_storage` |
| Parent gate / unlock | `local_auth` (biometrics) + math-question fallback |
| Push (parent devices) | `firebase_messaging` |
| Payments (v1.1+) | Stripe for physical prints; `purchases_flutter` (RevenueCat) for subscriptions later |

### Folder structure (feature-first)

```
lib/
  main.dart
  app/                 # router, theme, age-band config
  core/                # supabase client, errors, PII token utils, parental gate
  features/
    auth/              # parent sign-in, consent flow
    family/            # child profiles, PIN, kid-mode switcher
    friends/           # invites, pairing approvals
    book/              # library, book editor, page view
    characters/        # character creator, reference sheets
    helper/            # AI question helper UI
    voice/             # speech-to-text wrapper
    turns/             # async turn workflow
    publish/           # cover, PDF export, share approval
    parent_dashboard/  # approvals, activity, data deletion
  data/
    models/            # freezed models
    repositories/      # Supabase + local repos
supabase/
  migrations/          # versioned SQL (you review and apply)
  functions/           # Edge Functions
```

### Platform notes

- **iOS / Android:** Microphone + speech permissions. iOS on-device recognition (`requiresOnDeviceRecognition`) keeps audio off Apple's servers.
- **Web:** `speech_to_text` uses the browser's Web Speech API (Chrome sends audio to Google). Disclose this in the privacy policy, or disable voice on web for under-13s.
- **macOS:** Enable the `com.apple.security.network.client` and `com.apple.security.device.audio-input` entitlements.
- **Kids Category (Apple) / Designed for Families (Google):** No third-party ads or analytics SDKs. Put a parental gate before any external link, purchase or settings screen. Use first-party event logging into Supabase instead of Firebase Analytics.

---

## 4. Data model

> [!NOTE]
> This is the design. During implementation, each block becomes a versioned file under `supabase/migrations/` that **you review and apply yourself**. I won't run any DDL against your database.

```mermaid
erDiagram
  parents ||--o{ children : has
  children ||--o{ book_members : joins
  books ||--o{ book_members : has
  books ||--o{ pages : contains
  books ||--o{ characters : features
  pages ||--o{ page_characters : shows
  characters ||--o{ page_characters : appears
  books ||--o{ turns : has
  children ||--o{ friendships : pairs
  books ||--o{ invites : via
  books ||--o{ generation_jobs : queues
  books ||--o{ share_approvals : needs
  parents ||--o{ consent_records : gives
```

| Table | Key columns |
|---|---|
| `parents` | `id` (= `auth.users.id`), `display_name`, `consent_status`, `created_at` |
| `consent_records` | `parent_id`, `method` (card / k-ID), `scope` (`ai_processing`, `friend_collab`), `verified_at`, `revoked_at` |
| `children` | `id`, `parent_id`, `nickname`, `avatar_key`, `age_band`, `pin_hash`, `deleted_at` |
| `friendships` | `child_a`, `child_b`, `approved_by_parent_a`, `approved_by_parent_b`, `status` |
| `invites` | `code` (short, expiring), `inviter_child_id`, `book_id`, `expires_at`, `status` |
| `books` | `id`, `title`, `art_style`, `age_band`, `status` (draft / in_progress / awaiting_approval / published), `collab_mode` (solo / async / realtime), `current_turn_child_id` |
| `book_members` | `book_id`, `child_id`, `role` (owner / coauthor) |
| `characters` | `book_id`, `name`, `locked_description`, `reference_image_path`, `created_by_child_id`, `status` |
| `pages` | `book_id`, `page_number`, `text`, `author_child_id`, `scene_prompt`, `image_path`, `image_status`, `version`, `moderation_status` |
| `page_characters` | `page_id`, `character_id` |
| `turns` | `book_id`, `child_id`, `page_from`, `page_to`, `status`, `submitted_at` |
| `generation_jobs` | `type` (character / page / cover), `target_id`, `status`, `attempts`, `cost_units`, `error` |
| `moderation_events` | `subject_type`, `subject_id`, `verdict`, `categories`, `created_at` |
| `share_approvals` | `book_id`, `parent_id`, `approved_at` (book is shareable only when **all** member parents approve) |
| `usage_quotas` | `parent_id`, `period`, `images_used`, `images_limit` |
| `print_orders` (v1.1) | `book_id`, `parent_id`, `lulu_order_id`, `status`, `amount_cents` |

### RLS strategy

- Helper SQL functions (`security definer`, `stable`):
  - `my_child_ids()` returns the child IDs where `parent_id = auth.uid()`
  - `can_access_book(book_id)` checks for a `book_members` row whose `child_id` is in `my_child_ids()`
- Every table's policies reduce to those two checks.
- `children` `SELECT` RLS is strictly `parent_id = auth.uid()` so `pin_hash`, `parent_id`, and `age_band` are never readable by co-authoring families; shared-book co-author display metadata (`child_id`, `nickname`, `avatar_key`) is fetched via the `list_book_coauthor_profiles` RPC. Within a single family, a child's optional 4-digit `pin_hash` is a local UI convenience lock for siblings sharing a device, not a security boundary.
- `pages.text` can be updated by clients only when `author_child_id ∈ my_child_ids()` **and** it's that child's turn (or the book is solo).
- `pages.image_path`, `scene_prompt`, `moderation_status` and everything in `generation_jobs` are **service-role only** (written by Edge Functions).
- Storage buckets are private, with signed URLs. Path convention: `books/{book_id}/pages/{page_id}.png`. Bucket policies call `can_access_book()`.

---

## 5. Edge Functions

| Function | Purpose |
|---|---|
| `consent-start` / `consent-webhook` | Starts verifiable parental consent and records the result |
| `child-create` | Creates a child profile. Rejected unless consent is verified |
| `story-helper` | Socratic helper: returns 1–3 questions or word suggestions, never narrative |
| `moderate-text` | Checks every page submission before it's saved as visible to the co-author |
| `character-generate` | Kid description → safe locked description → reference sheet image |
| `page-illustrate` | Page text → scene prompt → image using character reference images |
| `turn-submit` | Validates and moderates, hands the turn to the friend, notifies their parent's device |
| `invite-create` / `invite-accept` | Book-scoped, expiring invite codes. Both parents must approve |
| `book-publish` | Locks the book, generates the cover, requests share approvals |
| `pdf-render` | Server-side print-quality PDF (client-side `pdf` package is fine for screen PDFs) |
| `account-delete` | COPPA right to delete: purges child rows, storage objects and AI job logs |
| `print-order` / `lulu-webhook` (v1.1) | Upscale, build print PDF, create Lulu order, track shipping |

All AI functions share middleware that (1) verifies the parent JWT and book access, (2) checks and decrements `usage_quotas`, (3) replaces nicknames with tokens, (4) logs to `moderation_events`.

---

## 6. The AI pipelines

### 6a. Writing helper ("kids remain the authors")

```mermaid
sequenceDiagram
  participant K as Kid
  participant A as App
  participant F as story-helper fn
  participant G as Gemini Flash
  K->>A: Taps "I'm stuck"
  A->>F: book context + current page text + age band
  F->>G: System prompt: ask questions only, never write story sentences
  G-->>F: JSON {questions[], word_ideas[]}
  F->>F: Validate: no item longer than 15 words, no narrative sentences, safety check
  F-->>A: Questions shown as bubbles
  K->>A: Kid types or speaks their own answer into the page
```

- Use **structured output (JSON schema)** so the model can't hand back a paragraph.
- Reject and retry if validation fails. Never fall back to showing raw model text.
- Optional "Fix my spelling" shows inline suggestions that the kid accepts one at a time. Nothing is rewritten automatically.
- Add an **authorship meter** on the published book: "100% written by Maya & Leo." It's a marketing asset and keeps you honest.

### 6b. Consistent characters

This is the riskiest technical piece, so **spike it in week 1.**

1. **Pick a book art style** from the presets below. Each preset is a fixed style prompt plus 1–2 style reference images that you create once. Generate every preset in Spike A and **let your son and his friend vote** on which 4 ship.

   | Preset | Look | Good for |
   |---|---|---|
   | Watercolor Storybook | Soft washes, warm light, classic picture book | All ages, bedtime stories |
   | Crayon & Pencil | Looks hand-drawn by a talented kid | 5–7, feels like *their* drawing |
   | Bold Comic | Clean ink lines, flat bright colors | 8–13, action and adventure |
   | Paper Cut-Out | Layered paper collage, textured | Fairy tales, animals |
   | Clay World | Soft 3D, claymation feel | Funny stories, younger kids |
   | Ink & Wash | Pen line with light color, classic style | 11–13, mystery and longer stories |

   All images are generated square, to fit the 8×8" page.
2. **Create a character:** the kid describes it (voice or text). Gemini Flash converts that into a **locked description** (species, colors, clothing, distinguishing features), passing it through the safety check.
3. **Generate a reference sheet:** a front-facing image on a plain background, in the book's style. The kid picks from 2 options or regenerates (counts against quota). The approved image becomes `reference_image_path`.
4. **Illustrate a page:**
   - Gemini Flash turns the kid's page text into a short **scene prompt** (setting, action, which characters, composition), using character IDs only, never kid names.
   - Call the Gemini image model with: style prompt + style reference + **each present character's reference image** + locked descriptions + scene prompt.
   - Run a post-generation safety check (Vertex safety attributes plus Cloud Vision SafeSearch as a second opinion).
5. **Regenerate** is limited (e.g. 2 free per page). The kid can also say "make the dragon bigger" for a targeted edit using the image-editing mode instead of full regeneration.

**Cost estimate** (Gemini image models are roughly \$0.04 per image at current list prices, so verify against current pricing):

| Item | Images |
|---|---|
| 3 characters × 2 options | 6 |
| 12 pages | 12 |
| Regenerations (~40%) | 5 |
| Cover | 2 |
| **Total** | **~25 images ≈ \$1.00 per book** + ~\$0.05 text calls |

That's comfortable against a \$25–35 printed book or a \$6–8/month subscription with a 4-book cap.

### 6c. Moderation layers

1. **Client:** soft profanity filter for instant feedback ("Let's try a different word").
2. **Server text check:** Gemini Flash classifier with a kid-specific policy (violence level by age band, no personal info like addresses, phone numbers, school names, full names). Detected PII is blocked with a gentle message. This matters for COPPA because kids will type their real info.
3. **Image check:** model safety filters + SafeSearch.
4. **Parent visibility:** every page from a friend shows up in the parent dashboard activity feed. Parents can hide a page or end a collaboration.

---

## 7. Collaboration flows

### Friend pairing (no discovery, no chat)

```mermaid
sequenceDiagram
  participant PA as Parent A
  participant PB as Parent B
  participant S as Server
  PA->>S: invite-create (child Maya, book X)
  S-->>PA: Code "TIGER-482" + share link (valid 72h)
  PA->>PB: Sends link by text/email (outside the app)
  PB->>S: Opens link → signs up → verifies consent → picks child Leo
  S->>PA: "Leo's parent wants to join Maya's book" (approve?)
  PA->>S: Approve
  S->>S: friendships(approved both) + book_members(Leo)
```

- Limit each child to **one active friend** in the MVP, as in your spec.
- Either parent can end the pairing at any time.

### Async turns (MVP)

```mermaid
stateDiagram-v2
  [*] --> MayaTurn
  MayaTurn --> Moderating: Maya taps "Pass to Leo"
  Moderating --> MayaTurn: Flagged (Maya edits)
  Moderating --> LeoTurn: Clean
  LeoTurn --> Moderating2: Leo taps "Pass to Maya"
  Moderating2 --> LeoTurn: Flagged
  Moderating2 --> MayaTurn: Clean
  MayaTurn --> AwaitingApproval: Either kid taps "Finish book" and the other agrees
  LeoTurn --> AwaitingApproval
  AwaitingApproval --> Published: Both parents approve
```

- **Turn unit is configurable per book:** 1 page / 1 chapter / "alternate ending" mode (the two kids each write a different last page and readers flip between them). This is how you run the experiment with your son.
- **Notifications go to the parent's device only:** "Leo added 2 pages to *The Moon Dragon*. It's Maya's turn!" In-app, Kid mode shows a "Your turn!" badge.
- **Collaborative character creation:** Kid A proposes a character, and Kid B can "add one detail" before the reference sheet is generated. This is cheap to build and likely the most fun part, so test it.

### Real-time mode (v1.2)

- Supabase Realtime **Presence** shows "Leo is here" plus a live cursor on the current page.
- **Broadcast** handles typing previews. Use **page-level locking** (one kid edits a page at a time) instead of CRDTs, which keeps it simple and avoids tug-of-war.
- Persist on blur or every few seconds with the `version` column for optimistic concurrency.

---

## 8. COPPA compliance checklist (US)

> [!WARNING]
> The FTC's amended COPPA Rule (compliance deadline April 2026) requires **separate verifiable consent for disclosing children's data to third parties** (your AI provider counts), a **written information security program**, and a **written data retention policy**. Budget a few hours with a privacy lawyer before public launch. It's cheap insurance.

- [ ] **Verifiable parental consent** before creating any child profile, staged by phase:

  | Phase | Method | Cost | Notes |
  |---|---|---|---|
  | Family beta (5–10 families) | **Signed consent form**: parent signs and uploads a photo/scan of the form | Free | A full FTC-recognized method. Covers friend collaboration and AI processing |
  | Free public launch | Signed form, or a provider (k-ID / PRIVO) if the form step hurts sign-ups | Free → per-user | **Don't** rely on "email plus" here: it's only allowed when kids' info isn't shared, and friend collaboration shares content |
  | When you sell books | **Card purchase** (Stripe) counts as consent if the cardholder is notified of the charge | Built into checkout | Upgrade consent automatically at the first print order |

  Build consent as a pluggable `consent_records.method` so you can swap methods without touching the rest of the app.
- [ ] Kids use **nicknames / first names only**, never full names, plus server-side PII scrubbing on all story text before a friend can see it.
- [ ] Separate consent checkboxes: (a) AI processing via Google Vertex AI, (b) collaborating with an approved friend.
- [ ] Direct notice to parents + a clear privacy policy (what's collected, why, who receives it, retention).
- [ ] **Voice:** transcribe on device, never store or upload audio. COPPA has an exception for audio used only to replace written words and deleted immediately.
- [ ] Data minimization: nickname, age band and avatar only. No birthdates (store the band), no photos of kids in the MVP.
- [ ] Parent dashboard: review all content, export, **delete the child and all data** (`account-delete`).
- [ ] Retention: delete unpublished drafts after N months of inactivity, purge AI job logs after 30 days.
- [ ] Vertex AI DPA signed. Confirm no training on your data and a logging/retention setting.
- [ ] No third-party ad or analytics SDKs.

---

## 9. Implementation plan (phased, ~10–12 hrs/week)

### Phase 0: Setup & risk spikes (weeks 1–2)

1. Create the Flutter project with all four platforms: `flutter create --platforms=ios,android,web,macos`.
2. Add Riverpod, go_router, supabase_flutter, freezed. Set up `dev` and `prod` flavors/env files.
3. Set up the Supabase project (dev) and the Supabase CLI locally (`supabase init`, `supabase start`).
4. Create a GCP project, enable Vertex AI, create a service account, store its key as an Edge Function secret.
5. **Spike A (critical): character consistency.** Write a throwaway Deno script that creates 2 characters and generates 6 pages. Check by eye: are they recognizably the same? Try 2–3 art styles. If results are weak, evaluate a fallback (e.g. Flux with reference images on fal.ai) **now**, not in month 3.
6. **Spike B:** `speech_to_text` on an iPad, an Android phone, Chrome and a Mac, with a 7–9 year old speaking. Check accuracy.
7. **Spike C:** test helper prompts with your son. Do the questions actually unstick him?

**Done when:** you have a folder of consistent illustrated pages and a helper prompt your son likes.

### Phase 1: Accounts, family & consent (weeks 3–5)

1. Migrations: `parents`, `children`, `consent_records`, RLS helper functions.
2. Parent sign-in: email magic link + Sign in with Apple + Google (Apple is required on iOS if you offer Google).
3. Consent flow: show the consent notice, parent downloads/signs the form and uploads a photo of it (private `consent` bucket). You review and approve it in a simple admin view, which flips `consent_status` to verified. Feature flag to skip in dev.
4. Child profile creation: nickname, avatar picker, age band, PIN.
5. Kid mode: avatar picker → PIN → kid home. Exit requires a parental gate (biometrics or a math question).
6. Parental gate component, reused everywhere (settings, links, purchases).

**Done when:** a parent can sign up, consent, add a child, and hand the device to the child.

### Phase 2: Solo book creation (weeks 6–10)

1. Migrations: `books`, `book_members`, `characters`, `pages`, `page_characters`, `generation_jobs`, `usage_quotas`, `moderation_events`, storage buckets + policies.
2. Book creation wizard: title → art style → (for 8–10) "What's your story about?" idea prompt via voice or text.
3. Character creator + `character-generate` function + Realtime job progress UI.
4. Page editor: text field + mic button + "I'm stuck" helper + word-count guidance by age band.
5. `moderate-text` on save, then `page-illustrate`.
6. Book reader view: page-flip UI, read-aloud for the 5–7 band.
7. Quotas: e.g. 30 images per child per month during beta.

**Done when:** your son can make a full illustrated book alone.

### Phase 3: Collaboration (weeks 11–14)

1. Migrations: `friendships`, `invites`, `turns`.
2. `invite-create` / `invite-accept` + deep links (`go_router` + universal links / app links; web URL fallback).
3. Dual-parent approval screens.
4. `turn-submit` + turn state machine + "Your turn!" UI.
5. Collaborative character creation ("add one detail").
6. Turn modes: page / chapter / alternate ending.
7. Push to parent devices (FCM; APNs via FCM on iOS and macOS; web push optional).

**Done when:** your son and his friend finish a book together on two different devices.

### Phase 4: Publish, share & parent dashboard (weeks 15–17)

1. `book-publish`: cover generation with "by Maya & Leo" (nicknames rendered as **text overlay in Flutter/PDF, never in the image prompt**).
2. Share approvals: both parents approve, then the book shows up in each family's library and can be shared through a **private, expiring view link** for grandparents (web reader, no account needed, no indexing).
3. PDF export (client-side `pdf` package; screen quality).
4. Parent dashboard: activity feed, pending approvals, hide a page, end pairing, export data, delete child.

**Done when:** the finished book can be shared with grandma via a private link and saved as a PDF.

### Phase 5: Hardening & family beta (weeks 18–20)

1. Privacy policy, terms, direct notice to parents, written security + retention policy.
2. `account-delete` + scheduled cleanup (pg_cron).
3. Error handling, retries, offline-friendly error states, image caching.
4. Accessibility pass (large tap targets, dyslexia-friendly font option, read-aloud).
5. Distribute: TestFlight (iOS + macOS), Play internal testing, web on a hidden URL.
6. **Beta with 5–10 families.** Measure: % of books finished, % starting a second book, which turn mode wins, how often the helper gets used, parent willingness to pay for print.

**MVP complete: about 5 months part-time.**

### v1.1 (weeks 21–28)

- **Print-on-demand:** upscale pages to 300 DPI (Vertex upscaling), build a print-spec PDF with bleed, use the **Lulu Print API** (hardcover/paperback, US shipping). Stripe checkout behind a parental gate. Physical goods don't need Apple/Google in-app purchase.
- **Offline drafting:** drift local DB mirrors `pages.text` drafts with a sync queue (last-write-wins per page + `version` check). Illustration requests queue until online.
- **App Store / Play submission** in the Kids / Families categories.

### v1.2+

- Real-time co-editing (Presence + page locks)
- Subscriptions via RevenueCat (more books/month, more art styles)
- Book series / shared "universe" with the same characters (retention)
- School/classroom mode (teacher accounts) as the B2B path

---

## 10. Testing strategy

- **Unit:** age-band config, PII tokenizer, turn state machine (Dart `test`).
- **Widget:** kid mode PIN, page editor, parental gate.
- **Integration:** full two-device collaboration flow against local Supabase (`integration_test`).
- **Edge Functions:** Deno tests with mocked Vertex responses; a red-team prompt set (kids trying to make the helper write the story, typing their address, violent content).
- **RLS tests:** SQL tests (pgTAP) proving family A can't read family B's books unless paired.

---

## 11. Decisions

| Question | Decision |
|---|---|
| Name | **StoryPals** |
| Art styles | 6 proposed presets (section 6b); kids vote on the final 4 |
| Book format | 8×8" square (revisit later) |
| Consent | Signed form during beta → card purchase when selling books (section 8) |

**Still open:** Beta pricing test: a free beta with a "would you pay \$X for a hardcover?" survey, or real paid print orders at the end of the beta? And should StoryPals get a new Supabase project, or reuse the existing "tinkertots" one?
