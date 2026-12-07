# BookFort Android release review · December 17, 2026

**Hold publication.** This review covers local build 1.0.1 (4) and read-only checks of the linked StoryPals project. No production settings, content or listings were changed.

## Evidence

- Signed AAB SHA-256 `fec7591e39d1c5a997688a45429e09ebd417fc1c2166b6c4d99758f1605afd39`. Verify future bundles with `python3 scripts/check_families_bundle.py build/verified/bookfort.aab`. Java verified the archive signature with a certificate trust-chain warning. Compare the upload certificate with Play Console before distributing. Check whether code 4 is unused.
- Only Internet, network state, billing, microphone and the package's internal receiver permission appear. Bundletool used local debug signing for emulator APKs. Launch and welcome → storyteller setup passed. Microphone remained denied. Production login, billing, dictation, network payloads and real-device behavior remain untested.
- Android uses the dedicated on-device SpeechRecognizer in MainActivity. Test with a supported language, no language pack, airplane mode, denied permission and permission revoked mid-dictation. Expect local transcription or typing fallback. Inspect authorized test traffic using synthetic stories. Distinguish microphone audio from saved text and generated narration.
- Latest linked migration 20261216155801. No ordinary public table lacked RLS. All buckets private. The daily maintenance dispatcher last succeeded and alert job was enabled. Zero queued storage cleanup rows, audio objects older than 31 days or moderation cache rows expired over 25 hours. A dispatch success cannot prove every downstream request completed.
- The [security advisor](https://supabase.com/dashboard/project/hrzihlgpgvnjjqjitftc/advisors/security) reported 30 warnings. Review 25 authenticated privileged routines for minimal grants and caller checks. The two anonymous entries are trigger/event-trigger functions enforce_book_page_limit and rls_auto_enable. Their grants alone do not show anonymous users can invoke them as ordinary RPCs. Pin touch_app_config_updated_at's search path, assess moving the public extension and enable leaked-password protection where supported. Test in staging before changing grants.
- Invitation creation and approval reference friend_collab and auth.uid(). Code acceptance calls approval. The authenticated grant_parent_consent RPC records an in-app choice as verified. It does not establish independent parental verification. Client email prompts cannot enforce that server-side. Require a trusted parent-verification result bound to the account, notice version, scopes and revocation state before child cloud access. Reject stale proofs, self-asserted grants and old client paths. Resolve existing families before rollout.
- With two synthetic families on staging, test invitation preview and approval, expired/replayed code, removal while signed in, withdrawn consent, old signed URLs, deletion of both owner and collaborator, report delivery and cleanup retries. Confirm support can investigate reports without forwarding child content to email.

## Play Console worksheet for the owner

Use [Families](https://support.google.com/googleplay/android-developer/answer/9893335), [Data safety](https://support.google.com/googleplay/android-developer/answer/10787469) and [RevenueCat guidance](https://www.revenuecat.com/docs/platform-resources/google-platform-resources/google-plays-data-safety) with the final build.

| Field | Draft answer or decision |
|---|---|
| Audience | Child-directed. Select only tested ages. For a 6–12 launch select 6–8 and 9–12. Confirm actual audience first. Legacy bands reaching 5 and 13 do not establish intended ages. Parent controls alone do not justify an adult group. |
| Ads and sales | No ads found. In-app purchases and subscriptions through Play Billing. Check pricing, dismissal and restore with a licensed tester. |
| IARC | Disclose user interaction and exchange of user-created text and images through private co-authoring. No public feed or anonymous chat found. Disclose AI illustrations and coaching where asked. Test reporting from reader and editor. |
| App access | Restricted. Enter working reviewer access privately in Console. Test the review password, parent controls, co-authoring and Plus access. |
| Privacy and deletion | https://bookfort.app/privacy and https://bookfort.app/privacy#your-choices. Live deletion section present. Publish the reviewed update and verify mailbox delivery and response. |
| Collection | Yes. Adult email, user IDs, names/nicknames if provided, child profile attributes, user-generated stories, prompts, illustrations, support and safety reports. Purposes include account management, functionality, safety and support. |
| Purchases | Purchase history for subscriptions and entitlement checks. Confirm whether IP-derived country requires approximate location. Check analytics, diagnostics, app activity and installation IDs against actual traffic and vendor settings. |
| Audio | No Android microphone upload found in source. Declare transmitted dictated text as content. Review generated audio storage separately. Verify on device before answering. |
| Sharing and security | Assess each recipient against service-provider and user-initiated exceptions. Document optional vs required flows separately. Verify TLS for every endpoint. Do not attest to independent certification without evidence. |

## Provider confirmation request

Send separately to Supabase, RevenueCat, Google Cloud for Vertex AI and the email provider. Include service tier, selected models, region and SDK versions. Do not attach real records.

> Googly, LLC operates BookFort, a child-directed storytelling app with parent accounts. Does our agreement permit this use, including users under 13? Please identify applicable terms, required settings, subprocessors, automatic identifiers, IP geolocation, training and human review, abuse monitoring, retention and backup periods, deletion APIs and any prohibited child data. Can you provide the applicable data processing agreement and written confirmation?

Review [Supabase terms](https://supabase.com/terms), [RevenueCat terms](https://www.revenuecat.com/terms/) and [Google Cloud service terms](https://cloud.google.com/terms/service-terms). Public terms alone did not establish approval for this configuration. Verify Google Play Billing, native speech and other bundled SDKs too.
