# BookFort Android release review

Treat children and users of unknown age as child users. Keep this release on hold until the following checks have evidence for the actual production build and services.

## Play Console

- Select only age groups the content and interaction design support. The parent setup and payment screens alone do not establish an adult audience. Match the store listing and screenshots to the selected ages.
- Disclose freeform co-authoring in IARC, including private codes, shared text and artwork, review controls and removal. Test with two families. Check that revoking access prevents further reads and edits, including existing sessions and cached media.
- Declare purchases and verify that Plus offers use store pricing, are dismissible and stay in parent areas. No ad SDK was identified in pubspec.yaml. Verify transitive dependencies and actual traffic before declaring no ads.
- Reconcile Data safety with requests, server logs and processor contracts. Inventory parent email, authentication and account IDs, nickname, avatar, age band, PIN handling, stories, prompts, illustrations, narration, moderation results, app check-ins, network metadata, purchase history and support. Distinguish on-device microphone access from transmitted transcripts. Test Android speech recognition offline and when on-device support disappears. Verify the fallback recognizer cannot transmit audio.
- Publish the reviewed landing/privacy.html at https://bookfort.app/privacy and test the deletion link and mailbox from outside the app. Verify deletion across storage, collaborator copies, logs and backups.

## Production evidence

- Inspect the final bundle manifest and capture network traffic during cold start, sign-in, child use, billing, sharing and deletion. Check for prohibited identifiers and precise location. Manifest exclusions alone cannot demonstrate this.
- Confirm child-directed use under the applicable Supabase, RevenueCat, Google Cloud AI and speech provider terms. Document retention, training, telemetry and subprocessors. Verify moderation of text and artwork before child access and test reporting and escalation for unsafe AI output.
- Validate direct parent notice and verifiable consent with privacy counsel for each market, including separate disclosure permission where required. An email account check confirms mailbox control only. Confirm that the backend enforces consent scopes and invitation permissions independently of the Flutter UI. Test wrong, expired and replayed codes and account changes. Review existing accounts for renewed permission.
- Adopt and enforce a written retention and deletion schedule by data category. The current public policy source explicitly says there is no fixed schedule. Record actual deletion jobs and backup expiry before changing that claim.

See [Google Play Families](https://support.google.com/googleplay/android-developer/answer/9893335) and the [FTC COPPA compliance plan](https://www.ftc.gov/business-guidance/resources/childrens-online-privacy-protection-rule-six-step-compliance-plan-your-business).
