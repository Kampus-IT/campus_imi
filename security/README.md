# Security review and staging gate

This directory is an isolated, **not production-ready** security candidate. It does not replace the root Firebase configuration or deploy anything. The baseline architecture is based on OWASP ASVS 5.0 (web/PWA and backend) and MASVS (Android/iOS); this is not a claim of compliance or certification.

## Design
- Deny by default; public content is limited to explicitly designated collections.
- Firebase Auth verified token, admin custom claim set by privileged server, server-managed group membership and roles.
- Sensitive profile data is owner/admin only; minimal directory projections are separate documents populated by a trusted backend.
- Validate mutable fields, chat identity, status and event state; direct point awards, role changes and finalization are denied. Audit logs and transactional event finalization belong on the backend.
- App Check complements authorization: register Web reCAPTCHA Enterprise, Android Play Integrity and iOS App Attest/DeviceCheck, observe metrics before enforcement.
- Firebase rules do not protect Supabase storage. Group materials require private buckets, authenticated server-mediated uploads/downloads, short-lived signed URLs and server-side file size/type checks. Review existing storage policies separately.

## Emulator
Use Node and Java supported by Firebase CLI. From this directory:

```sh
npm ci
npm test
```

The tests use the demo project and local Firestore only (synthetic fixtures). No service account or production credentials are required. The committed lockfile pins the test dependency tree. On 2026-12-30, all six test groups passed against the local Firestore emulator using synthetic fixtures. Re-run them after every rule change.

## Required release sequence (do not skip)
1. Record the actually deployed rules in the Firebase console; repository files are not proof of live configuration. Export backup and verify restoration in staging. Inventory IAM/service accounts and enabled products. Use a distinct staging project, not the live DB.
2. Audit existing admin, activist and group memberships against a trusted roster; provision admin custom claims with Admin SDK only. Review and rotate existing invitation codes through a controlled process.
3. Implement trusted registration/recovery callable(s): authenticated account, verified email, private invitations with rate limits and replay controls, validated membership provisioned by server. Move group directory and public user projection into the dedicated collections. Update Flutter registration, group/participant lookup and account deletion flows accordingly. Do not infer trusted membership from existing client data.
4. Implement server-side role administration and audit trail. Implement server-side event finalization/points in a transaction, enforcing current permissions, eligible participants and an idempotency marker. Review existing event attendance privacy and migrate per-user participation records if consent/visibility requires it. Update client calls. Review notification functions and dependencies.
5. Migrate storage policy and file references; restrict public buckets to intended public content. Review Firebase Storage rules if enabled. Implement App Check clients, test old-version upgrade and monitor metrics. Configure MFA for administrators where supported, password policy and email enumeration protection; review IAM least privilege and logs/alerts.
6. Test all roles and legitimate flows, including invitations, guest settings, profile edit/delete, organizers, support, admin data import, Android/iOS/PWA. Include positive and negative tests. Confirm queries match rule constraints. Validate backups, incident response, dependency review and data retention/deletion requirements.
7. Deploy using reviewed configuration only after the app and data migrations are ready, with a maintenance/rollback plan. Never run production deployment directly from this directory; do not revert to an open test ruleset.

## Known remaining work
The current client is not compatible with all candidate restrictions (registration, membership, private directory, account deletion, role administration and point finalization require corresponding backend/client changes). Existing memberships require verification; draft rules deliberately fail closed. Public news/maps/directory and event visibility require a data classification decision. Chat moderation must validate the referenced message server-side; material metadata and content authorization require storage integration. The emulator checks cover the listed rule scenarios only; full Flutter integration and broader regression coverage remain release gates.

## References
- https://asvs.owasp.org/
- https://mas.owasp.org/MASVS/
- https://firebase.google.com/docs/firestore/security/rules-fields
- https://firebase.google.com/docs/firestore/security/test-rules-emulator
- https://firebase.google.com/docs/app-check/monitor-metrics
