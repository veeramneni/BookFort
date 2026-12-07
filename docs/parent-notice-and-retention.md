# Parent notice and retention proposal

Internal draft for Googly, LLC. Obtain legal and operational approval before sending, adopting or publishing. Review the [FTC compliance plan](https://www.ftc.gov/business-guidance/resources/childrens-online-privacy-protection-rule-six-step-compliance-plan-your-business) and applicable regional rules. Choose a verification method suitable for disclosure to other families. Consider a signed form through a secure parent portal or a vetted verification provider. Do not request IDs by email.

## Direct notice draft for delivery before collection

**Subject — Your permission for your child to use BookFort**

Googly, LLC uses your email to set up a parent account and ask for permission. Before you agree, please read [our privacy policy](https://bookfort.app/privacy). We need your permission to create a cloud profile and process your child’s stories.

BookFort uses a nickname, avatar, profile settings, story text, prompts and artwork to save and illustrate books. Supabase stores account and book data. Google Cloud Vertex AI processes story materials for safety checks, writing suggestions, artwork and narration. We also use account identifiers, service activity and safety reports to operate and protect BookFort. Please keep real names and contact details out of stories. Dictation is optional. Saved dictated words become story text.

You can decline sharing with another family. If you separately approve co-authoring, the invited family can see profile details and shared book material and may keep copies. Siblings using your account can work together. You may remove a collaborator or revoke permission in the app. Contact support@bookfort.app to review, correct or delete information or stop further collection. You can delete your account in Parent Studio → Settings.

**Separate choices to record after parent verification**

- I am the parent or guardian and permit the cloud profile and story processing described above.
- Optional, off by default — I permit disclosure to families I separately approve for co-authoring.

Before use, insert the actual secure verification link, deadline and treatment of unanswered requests. Include operator contact details from the privacy page. Record the notice version, parent ID, verification method, timestamp and choices. Deliver a copy to the parent. Do not retain identity documents as proof by default.

## Proposed schedule for operations and counsel

Only cache rules below have implementation evidence. All other periods are proposed limits. No production deletion has been authorized.

| Data and purpose | Proposed retention and disposal |
|---|---|
| Pending account for permission | Expire after 14 days without approval. Notify parent before removing abandoned records. |
| Active profiles and books for family access | Until deletion or 24 months of inactivity. Notify at 60 and 15 days before inactivity deletion. Resolve subscriptions, shared ownership and export requests first. |
| Withdrawn consent | Stop affected processing immediately. Provide parent review/export and delete affected data within 30 days unless earlier deletion is requested or retention is legally required. |
| Narration and moderation caches | Existing daily sweep targets narration older than 30 days and expired one-hour moderation hashes. Monitor failures daily. |
| Reports and support for investigations | Review daily. Remove excerpts and case details within 90 days after closure unless a documented safety or legal hold applies. Review open cases monthly. |
| Security logs | 30 days unless tied to a documented investigation. Confirm provider settings and exclude prompts and credentials. |
| Verification and transaction evidence | Keep minimal evidence only for the period counsel identifies for each jurisdiction. Record the specific limit before adoption. |
| Backups and processor copies | Confirm contractual expiry and deletion instructions. Target 30 days after primary deletion. Reapply deletion records before making restored data available. |

Assign a privacy owner. Run aggregate dry runs before enabling deletion, test with synthetic accounts and keep dated deletion counts and exception reviews. Verify each vendor's actual retention before making promises to families.
